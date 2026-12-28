section .text
global solution
extern fly

solution:
    sub rsp, 8
    call fly
    add rsp, 8
    ret
