# x86-64-assembly-test-runner

## Run a program

A caller that runs one program several times builds it once, so building and running are two scripts.

`./bin/build-program.sh <program-dir>` assembles every `.asm` file in that folder with `nasm`, links the result with every `.c` file in it using `gcc`, and leaves the program in the folder as `program`.
Its output, error output and exit code are the assembler's and compiler's, so a program that doesn't assemble gives an exit code other than 0.

`./bin/run-program.sh <program-dir>` runs that program once.
The caller sets `INTEROP_CALLS` and `INTEROP_REPLIES` to the paths of two named pipes before it starts the script.
The program inherits them, and its library uses them to send each call to the caller and read the reply.
The program's output, error output and exit code are its own.

`bin/build-program.sh` and `bin/run-program.sh` each start by sending one line on the calls pipe, which names the runner's features: `@launched`, then `tests.results_per_test`, `tests.task_ids`, `programs.stdout` and `programs.stdout_per_line`, separated by tabs.

### Output

The build links with `-Wl,--wrap=printf,--wrap=puts,--wrap=putchar,--wrap=write`, so the student's `call puts wrt ..plt` calls `__wrap_puts` in `program-support/worlds_stdout.c`.
When one of these four functions prints to stdout, the program sends `@stdout_written`, the line of the call and the escaped text on the calls pipe, in place of the output.
The line comes from `addr2line`, as a world call's does.
A print from C code, or one made with a jump (`jmp puts wrt ..plt`), is sent with an empty line.
Other ways to print, such as `fputs` or a `write` system call made with `syscall`, go to stdout as before.

`./bin/run-tests-in-docker.sh` also runs `bin/run-program-tests.sh`, which builds and runs the programs in `program-tests/` with a stand-in for the caller.
