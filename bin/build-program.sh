#!/usr/bin/env sh

# Synopsis:
# Build the program in a folder once, so bin/run-program.sh can run it any number of times.

# Arguments:
# $1: path to the folder that holds the program's .asm and .c files, with main.asm as the student's file

# Output:
# The assembler's and compiler's output, error output and exit code.
# The built program is left in the folder as `program`,
# and the features it adds to the runner's are listed in `program.features`.
# If the program doesn't build, the script also sends an error_raised event to the caller for each error.

# Example:
# ./bin/build-program.sh path/to/program/folder/

if [ -z "$1" ]; then
    echo "usage: ./bin/build-program.sh path/to/program/folder/" >&2
    exit 1
fi

if [ -n "${INTEROP_CALLS:-}" ]; then
    printf '@launched\ttests.results_per_test\ttests.task_ids\tprograms.stdout\tprograms.structured_errors\tprograms.stdout_per_line\n' > "${INTEROP_CALLS}"
fi

runner_dir=$(cd "$(dirname "$0")/.." && pwd)
support_dir="${runner_dir}/program-support"

cd "$1" || exit 1

: > program.features

# The student's calls to printf, puts, putchar and write go to program-support/worlds_stdout.c,
# which sends what they print to the caller with the line of the call.
# program-support/worlds_errors.c reports a crash, so bin/run-program.sh can send it as an error.
link_support="-Wl,--wrap=printf,--wrap=puts,--wrap=putchar,--wrap=write ${support_dir}/worlds_stdout.o ${support_dir}/worlds_errors.o"

# The student's own code is built first, so the assembler's errors and warnings describe it.
# -g -F dwarf keeps each instruction's line number in the program.
# NASM's object files don't say whether the stack may hold code, and the linker warns unless it is told.
build_output=$(mktemp)
exit_code=0
for file in *.asm; do
    nasm -f elf64 -g -F dwarf -o "${file%.asm}.o" "${file}" 2>> "${build_output}" || exit_code=$?
done
if [ "${exit_code}" -eq 0 ]; then
    # shellcheck disable=SC2086
    gcc -g -Wall -Wextra -Wl,-z,noexecstack -o program *.o *.c ${link_support} 2>> "${build_output}"
    exit_code=$?
fi
cat "${build_output}" >&2

if [ "${exit_code}" -ne 0 ]; then
    "${runner_dir}/bin/program-errors.sh" compile "${build_output}"
    rm "${build_output}"
    exit "${exit_code}"
fi
rm "${build_output}"
"${runner_dir}/bin/program-errors.sh" functions .

if [ ! -f main.asm ]; then
    exit 0
fi

# Then the program is built again from a copy of main.asm that sends each line as it starts,
# and the registers and data each line changed. Every line keeps its number.
mkdir -p .worlds
other_objects=$(ls *.o | grep -vx main.o)
nm main.o > .worlds/symbols 2> /dev/null
# shellcheck disable=SC2046
awk -f "${runner_dir}/bin/world_results.awk" $(ls *.c 2> /dev/null) > .worlds/results
python3 "${runner_dir}/bin/trace_lines.py" main.asm .worlds/symbols .worlds/results > .worlds/main.asm || exit 0

# If the copy doesn't build, the program built from the student's code is kept, and no lines are sent.
# shellcheck disable=SC2086
if nasm -f elf64 -g -F dwarf -p "${support_dir}/worlds_trace.inc" -o .worlds/main.o .worlds/main.asm > /dev/null 2>&1 &&
    gcc -g -w -Wl,-z,noexecstack -o .worlds/program .worlds/main.o ${other_objects} *.c ${link_support} \
        "${support_dir}/worlds_trace.o" "${support_dir}/worlds_trace_entry.o" > /dev/null 2>&1; then
    mv .worlds/program program
    printf 'programs.executed_lines\n' >> program.features
fi
