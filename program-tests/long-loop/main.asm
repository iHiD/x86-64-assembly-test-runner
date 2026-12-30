%include "maze.inc"

section .text
global solution

solution:
    push rbx
    mov ebx, 0
.again: add ebx, 1
    cmp ebx, 4000
    jl .again
    call move
    pop rbx
    ret
