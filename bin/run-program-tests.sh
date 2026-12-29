#!/usr/bin/env sh

# Synopsis:
# Test bin/build-program.sh and bin/run-program.sh by building the programs in
# program-tests/ and running them with a stand-in for the caller on the other
# end of the two named pipes.

# Output:
# Outputs what differs from the expected calls, output and exit codes.

# Example:
# ./bin/run-program-tests.sh

exit_code=0
work_dir=$(mktemp -d)

# Copies a program's folder to a place the build can write to, and builds it.
# Every event the build sends is recorded in build-events.
# $1: program folder
build_program() {
    if [ -d "${work_dir}/program" ]; then rm -r "${work_dir}/program"; fi
    cp -r "$1" "${work_dir}/program"
    if [ -p "${work_dir}/build-calls" ]; then rm "${work_dir}/build-calls"; fi
    mkfifo "${work_dir}/build-calls"
    cat "${work_dir}/build-calls" > "${work_dir}/build-events" &
    reader=$!
    # The build opens the pipe more than once, so this end stays open until it has finished, as the caller's does.
    exec 7> "${work_dir}/build-calls"
    INTEROP_CALLS="${work_dir}/build-calls" bin/build-program.sh "${work_dir}/program" > "${work_dir}/build-output" 2>&1
    build_exit_code=$?
    exec 7>&-
    wait "${reader}"
}

# Runs the built program, records each line it sends, and answers each one with the given reply.
# $1: reply to each call
run_program() {
    if [ -p "${work_dir}/calls" ]; then rm "${work_dir}/calls" "${work_dir}/replies"; fi
    mkfifo "${work_dir}/calls" "${work_dir}/replies"
    : > "${work_dir}/received"

    INTEROP_CALLS="${work_dir}/calls" INTEROP_REPLIES="${work_dir}/replies" \
        bin/run-program.sh "${work_dir}/program" > "${work_dir}/output" 2>&1 &
    program=$!

    # A program that never opens the pipes would leave these opens waiting, so they run in the background.
    (
        exec 3< "${work_dir}/calls" 4> "${work_dir}/replies"
        while IFS= read -r call <&3; do
            printf '%s\n' "${call}" >> "${work_dir}/received"
            case "${call}" in @*) continue ;; esac
            case "${call}" in
                program_started*) printf 'ok\n' >&4 ;;
                *) printf '%b\n' "$1" >&4 ;;
            esac
        done
    ) &
    caller=$!

    wait "${program}"
    program_exit_code=$?
    # The caller may still be reading what the program sent. Opening a pipe to read and write doesn't wait,
    # and lets the caller's own opens finish if the program never opened the pipes.
    # The caller then reads to the end of the calls, and is stopped if it takes too long.
    exec 5<> "${work_dir}/calls" 6<> "${work_dir}/replies"
    exec 5>&- 6>&-
    (sleep 10; kill "${caller}" 2> /dev/null) &
    timer=$!
    wait "${caller}" 2> /dev/null
    kill "${timer}" 2> /dev/null
}

# Replaces each register value of 12 digits or more, which is an address, with <address>.
mask_addresses() {
    sed 's/^\(@variable_changed	[0-9]*	[a-z0-9]*	\)[0-9]\{12,\}$/\1<address>/' "$1"
}

check() {
    if [ "$2" != "$3" ]; then
        echo "$1: expected '$3', got '$2'"
        exit_code=1
    fi
}

echo "maze: one build, then three runs of it"
build_program program-tests/maze
check "maze: build exit code" "${build_exit_code}" 0
check "maze: build output" "$(cat "${work_dir}/build-output")" ""
# The runs below would fail if they built the program again.
rm "${work_dir}/program/main.asm"

echo "maze: comparing the calls to expected_calls.txt"
run_program 'ok\ttrue'
# An address in a register changes from run to run, so it is left out.
mask_addresses "${work_dir}/received" |
    diff - program-tests/maze/expected_calls.txt || exit_code=1
check "maze: exit code" "${program_exit_code}" 0
# The program's puts comes as an event, so nothing reaches its output.
check "maze: output" "$(cat "${work_dir}/output")" ""

echo "maze: a failed call stops the program"
run_program 'error\tYou walked into a wall'
check "maze, failed call: calls" "$(tr '\n\t' ', ' < "${work_dir}/received")" "@launched tests.results_per_test tests.task_ids programs.stdout programs.structured_errors programs.stdout_per_line programs.executed_lines,program_started 0,@line_started 13,@variable_changed 13 flags ----,@line_started 15,move 15,"
check "maze, failed call: exit code" "${program_exit_code}" 1

echo "maze: a done reply ends the program"
run_program 'done'
check "maze, done: calls" "$(tr '\n\t' ', ' < "${work_dir}/received")" "@launched tests.results_per_test tests.task_ids programs.stdout programs.structured_errors programs.stdout_per_line programs.executed_lines,program_started 0,@line_started 13,@variable_changed 13 flags ----,@line_started 15,move 15,"
check "maze, done: exit code" "${program_exit_code}" 0

echo "does-not-assemble: the assembler's error and exit code come back from the build"
build_program program-tests/does-not-assemble
check "does-not-assemble: build exit code" "${build_exit_code}" 1
grep -q "main.asm:5: error" "${work_dir}/build-output" || {
    echo "does-not-assemble: the build's output has no error for line 5"
    cat "${work_dir}/build-output"
    exit_code=1
}

echo "does-not-assemble: a program that wasn't built doesn't run"
run_program 'ok'
check "does-not-assemble: exit code" "${program_exit_code}" 1
grep -q "Run bin/build-program.sh first" "${work_dir}/output" || {
    echo "does-not-assemble: the output doesn't say that the program wasn't built"
    exit_code=1
}

for name in syntax-errors compile-errors undefined-reference absolute-address; do
    echo "${name}: the build sends one event for each error"
    build_program "program-tests/${name}"
    check "${name}: build exit code" "${build_exit_code}" 1
    diff "${work_dir}/build-events" "program-tests/${name}/expected_events.txt" || exit_code=1
done

for name in crash divide-by-zero; do
    echo "${name}: the run sends the signal and the places in main.asm that were running"
    build_program "program-tests/${name}"
    check "${name}: build exit code" "${build_exit_code}" 0
    run_program 'ok'
    diff "${work_dir}/received" "program-tests/${name}/expected_calls.txt" || exit_code=1
done
check "divide-by-zero: exit code" "${program_exit_code}" 136

echo "crash-in-library: a crash inside the C library is sent with the line that called it"
build_program program-tests/crash-in-library
run_program 'ok'
check "crash-in-library: exit code" "${program_exit_code}" 139
# The address of the fault depends on how the C library reads the string, so it is left out.
check "crash-in-library: error" "$(grep '^@error' "${work_dir}/received" | sed 's/ at address 0x[0-9a-f]*//' | tr '\n\t' ', ')" "@error_raised runtime 9 SIGSEGV Segmentation fault file main.asm,@error_frame_added 9 main.asm solution,"

echo "lines: each line as it starts, and the registers and data it changed"
build_program program-tests/lines
check "lines: build exit code" "${build_exit_code}" 0
check "lines: features" "$(cat "${work_dir}/program/program.features")" "programs.executed_lines"
run_program 'ok\ttrue'
diff "${work_dir}/received" program-tests/lines/expected_calls.txt || exit_code=1

echo "long-loop: the lines stop after 10,000"
build_program program-tests/long-loop
run_program 'ok'
check "long-loop: lines" "$(grep -c '^@line_started' "${work_dir}/received")" 10000
check "long-loop: end" "$(tail -n 2 "${work_dir}/received" | tr '\n\t' ', ')" "@lines_stopped 11,move 12,"

echo "traced-copy-fails: the program built from the student's code runs without lines"
build_program program-tests/traced-copy-fails
check "traced-copy-fails: build exit code" "${build_exit_code}" 0
run_program 'ok'
check "traced-copy-fails: calls" "$(tr '\n\t' ', ' < "${work_dir}/received")" "@launched tests.results_per_test tests.task_ids programs.stdout programs.structured_errors programs.stdout_per_line,program_started 0,move 12,"

echo "prints: each print to stdout comes as an event with its line"
build_program program-tests/prints
check "prints: build exit code" "${build_exit_code}" 0
run_program 'ok'
mask_addresses "${work_dir}/received" | diff - program-tests/prints/expected_calls.txt || exit_code=1
check "prints: output" "$(cat "${work_dir}/output")" "plain"

rm -r "${work_dir}"
exit ${exit_code}
