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
# $1: program folder
build_program() {
    if [ -d "${work_dir}/program" ]; then rm -r "${work_dir}/program"; fi
    cp -r "$1" "${work_dir}/program"
    bin/build-program.sh "${work_dir}/program" > "${work_dir}/build-output" 2>&1
    build_exit_code=$?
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
diff "${work_dir}/received" program-tests/maze/expected_calls.txt || exit_code=1
check "maze: exit code" "${program_exit_code}" 0
# The program's puts comes as an event, so nothing reaches its output.
check "maze: output" "$(cat "${work_dir}/output")" ""

echo "maze: a failed call stops the program"
run_program 'error\tYou walked into a wall'
check "maze, failed call: calls" "$(tr '\n\t' ', ' < "${work_dir}/received")" "@launched tests.results_per_test tests.task_ids programs.stdout programs.stdout_per_line,program_started 0,move 15,"
check "maze, failed call: exit code" "${program_exit_code}" 1

echo "maze: a done reply ends the program"
run_program 'done'
check "maze, done: calls" "$(tr '\n\t' ', ' < "${work_dir}/received")" "@launched tests.results_per_test tests.task_ids programs.stdout programs.stdout_per_line,program_started 0,move 15,"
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

echo "prints: each print to stdout comes as an event with its line"
build_program program-tests/prints
check "prints: build exit code" "${build_exit_code}" 0
run_program 'ok'
diff "${work_dir}/received" program-tests/prints/expected_calls.txt || exit_code=1
check "prints: output" "$(cat "${work_dir}/output")" "plain"

rm -r "${work_dir}"
exit ${exit_code}
