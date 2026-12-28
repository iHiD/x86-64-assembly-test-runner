%include "maze.inc"

section .text
global solution

solution:
    sub rsp, 8
    call move
    mov eax, 10
    xor ecx, ecx
    cdq
    idiv ecx
    add rsp, 8
    ret
