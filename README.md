# x86-64-assembly-test-runner

## Run a program

A caller that runs one program several times builds it once, so building and running are two scripts.

`./bin/build-program.sh <program-dir>` assembles every `.asm` file in that folder with `nasm`, links the result with every `.c` file in it using `gcc`, and leaves the program in the folder as `program`.
Its output, error output and exit code are the assembler's and compiler's, so a program that doesn't assemble gives an exit code other than 0.

`./bin/run-program.sh <program-dir>` runs that program once.
The caller sets `INTEROP_CALLS` and `INTEROP_REPLIES` to the paths of two named pipes before it starts the script.
The program inherits them, and its library uses them to send each call to the caller and read the reply.
The program's output, error output and exit code are its own.

`bin/build-program.sh` and `bin/run-program.sh` each start by sending one line on the calls pipe, which names the runner's features: `@launched`, then `tests.results_per_test`, `tests.task_ids` and `programs.stdout`, separated by tabs.
`bin/run-program.sh` adds `programs.executed_lines` when the build has added it.

### Executed lines

Once the student's code has built, `bin/build-program.sh` builds the program again from a copy of `main.asm` in `.worlds/main.asm`, written by `bin/trace_lines.py`.
The copy keeps every instruction of `main.asm` as it is, at the same address and line, and adds the tracer's tables in data sections after the student's code.
Each macro defined in `main.asm` or in an include file in the folder is declared `.nolist` in the copy, so its instructions have the line that uses it in the program's debug information.

The traced program is linked with `-Wl,--wrap=solution`, so `main` calls `__wrap_solution` in `program-support/worlds_step_start.asm`.
It sets up a `SIGTRAP` handler in `program-support/worlds_step.c`, sets the CPU's trap flag, and calls `solution`.
The CPU then raises a debug exception after each instruction, and Linux sends the program `SIGTRAP`, with every register in the handler's context.
The build writes the address where each instruction line of `main.asm` starts to `program.lines`, from `objdump --dwarf=decodedline`.
When the next instruction starts a line, the handler calls the tracer in `program-support/worlds_trace.c`.

The handler doesn't step through code outside `main.asm`.
When a step leaves `main.asm` and the top of the stack is a return address into it, the handler writes an `int3` at that address and clears the trap flag.
When the call returns, the `int3` sends `SIGTRAP`, and the handler puts the byte back and steps on.
A `syscall` is stepped over the same way, because Linux traps one instruction late after one.
After the line limit, the handler clears the trap flag, and the program runs at full speed.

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
A student who installs a `SIGTRAP` handler, uses `int3`, or clears the trap flag with `popfq` will stop the trace.
Stores to the stack aren't sent.

`./bin/run-tests-in-docker.sh` also runs `bin/run-program-tests.sh`, which builds and runs the programs in `program-tests/` with a stand-in for the caller.
