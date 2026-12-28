default rel

%include "maze.inc"

section .rodata
one:     db `one %d\n`, 0
two:     db `two\tlines\nand a back\\slash`, 0
bang:    db "!", 0
written: db `written\n`
plain:   db `plain\n`

section .text
global solution
extern printf, puts, putchar, write

; The write system call at the end goes straight to stdout.
solution:
    sub rsp, 8
    lea rdi, [one]
    mov esi, 1
    xor eax, eax
    call printf wrt ..plt
    lea rdi, [two]
    call puts wrt ..plt
    mov edi, 'q'
    call putchar wrt ..plt
    call move
    lea rdi, [bang]
    call puts wrt ..plt
    mov edi, 1
    lea rsi, [written]
    mov edx, 8
    call write wrt ..plt
    mov eax, 1
    mov edi, 1
    lea rsi, [plain]
    mov edx, 6
    syscall
    add rsp, 8
    ret
