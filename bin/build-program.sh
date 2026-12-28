#!/usr/bin/env sh

# Synopsis:
# Build the program in a folder once, so bin/run-program.sh can run it any number of times.

# Arguments:
# $1: path to the folder that holds the program's .asm and .c files, with main.asm as the student's file

# Output:
# The assembler's and compiler's output, error output and exit code.
# The built program is left in the folder as `program`.
# If the program doesn't build, the script also sends an error_raised event to the caller for each error.

# Example:
# ./bin/build-program.sh path/to/program/folder/

if [ -z "$1" ]; then
    echo "usage: ./bin/build-program.sh path/to/program/folder/" >&2
    exit 1
fi

if [ -n "${INTEROP_CALLS:-}" ]; then
    printf '@launched\ttests.results_per_test\ttests.task_ids\tprograms.stdout\tprograms.structured_errors\n' > "${INTEROP_CALLS}"
fi

runner_dir=$(cd "$(dirname "$0")/.." && pwd)
support_dir="${runner_dir}/program-support"

cd "$1" || exit 1

# -g -F dwarf keeps each instruction's line number in the program.
# NASM's object files don't say whether the stack may hold code, and the linker warns unless it is told.
# program-support/worlds_errors.c reports a crash, so bin/run-program.sh can send it as an error.
build_output=$(mktemp)
exit_code=0
for file in *.asm; do
    nasm -f elf64 -g -F dwarf -o "${file%.asm}.o" "${file}" 2>> "${build_output}" || exit_code=$?
done
if [ "${exit_code}" -eq 0 ]; then
    gcc -g -Wall -Wextra -Wl,-z,noexecstack -o program *.o *.c "${support_dir}/worlds_errors.o" 2>> "${build_output}"
    exit_code=$?
fi
cat "${build_output}" >&2

if [ "${exit_code}" -ne 0 ]; then
    "${runner_dir}/bin/program-errors.sh" compile "${build_output}"
else
    "${runner_dir}/bin/program-errors.sh" functions .
fi
rm "${build_output}"
exit "${exit_code}"
