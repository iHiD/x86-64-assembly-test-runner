default rel

%include "maze.inc"

section .rodata
finished: db "Finished", 0

section .text
global solution
extern puts

solution:
    sub rsp, 8

    call move
    call can_move
    test eax, eax
    jz .done
    call turn_left

.done:
    lea rdi, [finished]
    call puts wrt ..plt

    add rsp, 8
    ret
