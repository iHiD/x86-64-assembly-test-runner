; bin/build-program.sh links the traced program with -Wl,--wrap=solution, so main calls __wrap_solution.
; It sets up the handler in worlds_step.c, sets the trap flag (bit 8 of the flags) and calls solution.
; The CPU traps after the instruction that follows popfq, so the first step is solution's first instruction.
; The registers and flags that main left are put back first, so solution starts as it would untraced.

        default rel
        section .text
        global  __wrap_solution
        global  __worlds_solution_returned
        extern  __real_solution
        extern  __worlds_step_setup

__wrap_solution:
        push    rbx                     ; solution starts with the stack where a call from main leaves it
        pushfq
        push    rax
        push    rcx
        push    rdx
        push    rsi
        push    rdi
        push    r8
        push    r9
        push    r10
        push    r11
        call    __worlds_step_setup wrt ..plt
        mov     [__worlds_stepping], eax
        pop     r11
        pop     r10
        pop     r9
        pop     r8
        pop     rdi
        pop     rsi
        pop     rdx
        pop     rcx
        pop     rax
        cmp     dword [__worlds_stepping], 0
        je      __worlds_unstepped
        or      qword [rsp], 0x100
        popfq
        call    __real_solution
__worlds_solution_returned:
        pop     rbx
        ret
__worlds_unstepped:
        popfq
        call    __real_solution
        pop     rbx
        ret

        section .bss
__worlds_stepping:
        resd    1

        section .note.GNU-stack noalloc noexec nowrite progbits
