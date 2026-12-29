section .text
global solution
extern puts

; puts reads a string from address 8, which isn't mapped.
solution:
    sub rsp, 8
    mov edi, 8
    call puts wrt ..plt
    add rsp, 8
    ret
