# x86-64-assembly-test-runner

## Run a program

A caller that runs one program several times builds it once, so building and running are two scripts.

`./bin/build-program.sh <program-dir>` assembles every `.asm` file in that folder with `nasm`, links the result with every `.c` file in it using `gcc`, and leaves the program in the folder as `program`.
Its output, error output and exit code are the assembler's and compiler's, so a program that doesn't assemble gives an exit code other than 0.

`./bin/run-program.sh <program-dir>` runs that program once.
The caller sets `INTEROP_CALLS` and `INTEROP_REPLIES` to the paths of two named pipes before it starts the script.
The program inherits them, and its library uses them to send each call to the caller and read the reply.
The program's output, error output and exit code are its own.

`bin/build-program.sh` and `bin/run-program.sh` each start by sending one line on the calls pipe, which names the runner's features: `@launched`, then `tests.results_per_test`, `tests.task_ids`, `programs.stdout`, `programs.structured_errors` and `programs.stdout_per_line`, separated by tabs.
`bin/run-program.sh` adds `programs.executed_lines` when the build has added it.

### Executed lines

Once the student's code has built, `bin/build-program.sh` builds the program again from a copy of `main.asm` in `.worlds/main.asm`, written by `bin/trace_lines.py`.
NASM reads one statement on each line, so the copy puts `__worlds_line <line>` on a line of its own before each instruction, after the line's label.
`%line` directives give every line of the copy its number in `main.asm`, in NASM's messages and in the program's debug information:

```
%line 15+0 main.asm
.loop:
__worlds_line 15
       call can_move
%line 15+1 main.asm
```

NASM 3.01 counts on by one before the line after `%line`, so `%line 15+1` makes the next line 16.

The macro (`program-support/worlds_trace.inc`, included with `nasm -p`) steps past the 128 bytes below `rsp`, pushes the line and calls `program-support/worlds_trace_entry.asm`.
That routine saves every register, the flags and the SSE registers, calls the tracer in `program-support/worlds_trace.c`, and puts them all back.
The tracer sends `@line_started` for each line, after `@variable_changed` for each register and data label that the line before it changed.

- **Registers.** `shown_registers` at the top of `program-support/worlds_trace.c` lists the registers that are sent: `rax`, `rbx`, `rcx`, `rdx`, `rsi`, `rdi`, `r8` to `r15` and the flags.
  `rbp` and `rsp` are left out, because they change with every function's stack frame.
  If a line names a register by a smaller part, such as `eax`, `ax`, `al` or `ah`, its change is sent with that name and the part's value.
  Otherwise it is sent with its 64-bit name.
  Values are signed decimal numbers.
- **Flags.** A line that sets the flags, such as `cmp`, `test` or `add`, sends them as `flags`, with a letter for each flag that is set (`S` sign, `Z` zero, `C` carry, `O` overflow, such as `-Z--`), if they differ from the last flags sent.
- **Calls out of `main.asm`.** A call into C (`call move`, `call puts wrt ..plt`, `call rax`, or a `syscall`) changes `rax`, `rcx`, `rdx`, `rsi`, `rdi`, `r8` to `r11` and the flags as it likes.
  So after one, only its result is sent: nothing for a world function that returns `void`, `eax` for one that returns a number or a boolean, and `rax` for anything else.
  `bin/world_results.awk` reads what each function returns from the program's `.c` files.
- **Calls inside `main.asm`.** A change made in a function the student wrote is sent with that function's line.
- **Macros.** A line that uses a macro defined in `main.asm` is one line. If the macro calls out of `main.asm`, only changes to `rbx`, `rbp` and `r12` to `r15` are sent for it.
- **Data labels.** A label in a data section with numbers after it, such as `counter: dd 0` or `pair dq 1, 2`, is compared after each line too, and sent by its name.
  A label with several numbers is sent as a list (`{1, 2, 3}`).
  `db`, `dw`, `dd`, `dq`, `resb`, `resw`, `resd`, `resq` and `times` are read, and `dd` or `dq` with a number such as `1.5` is read as floating point.
- **A line limit.** After 10,000 lines the tracer sends `@lines_stopped` and no more lines or changes.
- **A fallback.** If the copy doesn't build, the build keeps the program built from the student's code, and leaves `programs.executed_lines` out of `@launched`.
  The build lists the features it added in `program.features`, and `bin/run-program.sh` reads them.

Events wait in a buffer, which the tracer sends before each line that calls out of `main.asm`, so the caller reads lines and calls in the order they happened.

Only `main.asm` is traced.
The macro adds 20 to 23 bytes before each instruction line, so code that jumps into a table of instructions with a fixed stride will land in the wrong place.
Stores to the stack aren't sent.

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

### Output

The build links with `-Wl,--wrap=printf,--wrap=puts,--wrap=putchar,--wrap=write`, so the student's `call puts wrt ..plt` calls `__wrap_puts` in `program-support/worlds_stdout.c`.
When one of these four functions prints to stdout, the program sends `@stdout_written`, the line of the call and the escaped text on the calls pipe, in place of the output.
The line comes from `addr2line`, as a world call's does.
A print from C code, or one made with a jump (`jmp puts wrt ..plt`), is sent with an empty line.
Other ways to print, such as `fputs` or a `write` system call made with `syscall`, go to stdout as before.


`./bin/run-tests-in-docker.sh` also runs `bin/run-program-tests.sh`, which builds and runs the programs in `program-tests/` with a stand-in for the caller.
