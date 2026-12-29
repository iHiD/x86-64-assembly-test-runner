section .text
global solution

%macro bump 1
    inc %1, 3
%endmacro

solution:
    mov eax, ebx, ecx
    bump eax
    call nowhere
    ret
