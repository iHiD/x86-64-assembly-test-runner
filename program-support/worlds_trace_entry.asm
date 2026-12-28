; __worlds_line calls this after stepping past the red zone and pushing the line.
; It saves every general register and the flags in a frame, saves the x87 and SSE registers with fxsave,
; calls __worlds_trace (in worlds_trace.c) with the line and the frame, and then puts everything back.
;
; The frame holds, from its start up:
;   0 to 120    rax, rbx, rcx, rdx, rsi, rdi, rbp, rsp, r8 to r15, as the student's code had them
;   128         the flags (rflags)
;   136         the return address into __worlds_line
;   144         the line
;   152 to 279  the red zone that __worlds_line stepped past
; So the student's rsp is the frame's start plus 280.

        section .text
        global  __worlds_trace_entry
        extern  __worlds_trace

__worlds_trace_entry:
        pushfq
        push    r15
        push    r14
        push    r13
        push    r12
        push    r11
        push    r10
        push    r9
        push    r8
        push    rax                     ; replaced by the student's rsp below
        push    rbp
        push    rdi
        push    rsi
        push    rdx
        push    rcx
        push    rbx
        push    rax
        lea     rax, [rsp + 280]
        mov     [rsp + 56], rax
        mov     rbp, rsp
        ; The C code needs a stack at a multiple of 16 bytes, and fxsave needs one too.
        and     rsp, -16
        sub     rsp, 512
        fxsave64 [rsp]
        cld
        mov     edi, [rbp + 144]
        mov     rsi, rbp
        call    __worlds_trace wrt ..plt
        fxrstor64 [rsp]
        mov     rsp, rbp
        pop     rax
        pop     rbx
        pop     rcx
        pop     rdx
        pop     rsi
        pop     rdi
        pop     rbp
        lea     rsp, [rsp + 8]
        pop     r8
        pop     r9
        pop     r10
        pop     r11
        pop     r12
        pop     r13
        pop     r14
        pop     r15
        popfq
        ret     8

        section .note.GNU-stack noalloc noexec nowrite progbits
