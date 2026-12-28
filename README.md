# x86-64-assembly-test-runner

## Run a program

A caller that runs one program several times builds it once, so building and running are two scripts.

`./bin/build-program.sh <program-dir>` assembles every `.asm` file in that folder with `nasm`, links the result with every `.c` file in it using `gcc`, and leaves the program in the folder as `program`.
Its output, error output and exit code are the assembler's and compiler's, so a program that doesn't assemble gives an exit code other than 0.

`./bin/run-program.sh <program-dir>` runs that program once.
The caller sets `INTEROP_CALLS` and `INTEROP_REPLIES` to the paths of two named pipes before it starts the script.
The program inherits them, and its library uses them to send each call to the caller and read the reply.
The program's output, error output and exit code are its own.

`bin/build-program.sh` and `bin/run-program.sh` each start by sending one line on the calls pipe, which names the runner's features: `@launched`, then `tests.results_per_test`, `tests.task_ids`, `programs.stdout` and `programs.structured_errors`, separated by tabs.

### Errors

If the program doesn't build, `bin/build-program.sh` sends an `@error_raised` event for each error from NASM, the compiler or the linker, with the line, `file` and `raw`.

- NASM writes `main.asm:5: error: <message>`. A message about how the line is written, such as ``instruction expected, found `movv eax'`` or `expression syntax error`, is sent with the kind `syntax`. Others, such as `invalid combination of opcode and operands` or ``symbol `nowhere' not defined``, are sent with the kind `compile`.
  NASM stops after the first pass that has errors, so a syntax error can hide later errors.
- An error inside a macro is sent at the line that uses the macro, then an `@error_frame_added` gives the line in the macro and the macro's name.
- A linker error such as ``undefined reference to `fly'`` gives the line of the call.
- If an instruction uses an absolute address (`mov eax, [count]` without `default rel`), the linker names no line. The build finds it from `main.o`'s relocations and line table.
- NASM gives no columns.

If the program crashes, `program-support/worlds_errors.c` catches the signal and writes a report, and `bin/run-program.sh` sends an `@error_raised` event of kind `runtime`.
Its type is the signal's name, such as `SIGSEGV`, and its line is the instruction in `main.asm` that crashed.
Dividing by zero raises `SIGFPE`, with the message `Division by zero`.
If the crash happened inside the C library, the line is the student's call into it.
An `@error_frame_added` event follows for each function in `main.asm` that was running.
The report lists each word on the stack that is a return address just after a call, and what that call called, so a return address left over from an earlier call is passed over.
A function is a label that the file makes global or calls with `call`.
The program then ends with 128 plus the signal's number, as a program killed by the signal does.

`./bin/run-tests-in-docker.sh` also runs `bin/run-program-tests.sh`, which builds and runs the programs in `program-tests/` with a stand-in for the caller.
