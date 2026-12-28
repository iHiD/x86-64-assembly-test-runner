#!/usr/bin/env sh

# Synopsis:
# Build the program in a folder once, so bin/run-program.sh can run it any number of times.

# Arguments:
# $1: path to the folder that holds the program's .asm and .c files

# Output:
# The assembler's and compiler's output, error output and exit code.
# The built program is left in the folder as `program`.

# Example:
# ./bin/build-program.sh path/to/program/folder/

if [ -z "$1" ]; then
    echo "usage: ./bin/build-program.sh path/to/program/folder/" >&2
    exit 1
fi

if [ -n "${INTEROP_CALLS:-}" ]; then
    printf '@launched\ttests.results_per_test\ttests.task_ids\tprograms.stdout\tprograms.stdout_per_line\n' > "${INTEROP_CALLS}"
fi

runner_dir=$(cd "$(dirname "$0")/.." && pwd)
support_dir="${runner_dir}/program-support"

cd "$1" || exit 1

# -g -F dwarf keeps each instruction's line number in the program.
for file in *.asm; do
    nasm -f elf64 -g -F dwarf -o "${file%.asm}.o" "${file}" || exit
done

# NASM's object files don't say whether the stack may hold code, and the linker warns unless it is told.
# The student's calls to printf, puts, putchar and write go to program-support/worlds_stdout.c,
# which sends what they print to the caller with the line of the call.
exec gcc -g -Wall -Wextra -Wl,-z,noexecstack \
    -Wl,--wrap=printf,--wrap=puts,--wrap=putchar,--wrap=write \
    -o program *.o *.c "${support_dir}/worlds_stdout.o"
