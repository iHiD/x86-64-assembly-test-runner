#!/usr/bin/env sh

# Synopsis:
# Run the program in a folder once, after bin/build-program.sh has built it.

# Arguments:
# $1: path to the folder that holds the program

# Environment:
# INTEROP_CALLS and INTEROP_REPLIES are the paths of two named pipes, set by the caller.
# The program inherits them, and its library uses them to talk to the caller.

# Output:
# The program's output, error output and exit code.
# If the program crashes, the script also sends an error_raised event to the caller,
# then an error_frame_added event for each place in main.asm that was running.

# Example:
# INTEROP_CALLS=/tmp/calls INTEROP_REPLIES=/tmp/replies ./bin/run-program.sh path/to/program/folder/

if [ -z "$1" ]; then
    echo "usage: ./bin/run-program.sh path/to/program/folder/" >&2
    exit 1
fi

# The program inherits this open end of the calls pipe, so a caller that reads
# the pipe until it closes also reads the program's calls.
# The build lists the features it added, one on each line, in program.features.
if [ -n "${INTEROP_CALLS:-}" ]; then
    exec 9> "${INTEROP_CALLS}"
    {
        printf '@launched\ttests.results_per_test\ttests.task_ids\tprograms.stdout\tprograms.structured_errors\tprograms.stdout_per_line'
        if [ -f "$1/program.features" ]; then
            while IFS= read -r feature; do printf '\t%s' "${feature}"; done < "$1/program.features"
        fi
        printf '\n'
    } >&9
fi

runner_dir=$(cd "$(dirname "$0")/.." && pwd)

cd "$1" || exit 1

if [ ! -x program ]; then
    echo "$1 has no built program. Run bin/build-program.sh first." >&2
    exit 1
fi

crash_report=$(mktemp)
trap 'rm "${crash_report}"; exit 143' TERM

# The shell stays, so that it can send a crash as an error once the program has ended.
PROGRAM_CRASH_REPORT="${crash_report}" ./program
exit_code=$?

if [ -s "${crash_report}" ]; then
    "${runner_dir}/bin/program-errors.sh" crash . "${crash_report}"
fi
rm "${crash_report}"
exit "${exit_code}"
