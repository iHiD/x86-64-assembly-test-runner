%include "maze.inc"

section .text
global solution

solution:
    sub rsp, 8
    call move
    call read_nothing
    add rsp, 8
    ret

read_nothing:
    xor eax, eax
    mov rcx, [rax]
    ret
