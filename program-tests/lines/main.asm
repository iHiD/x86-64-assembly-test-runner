default rel

%include "maze.inc"

section .data
moves:  dd 0
pair    dq 1, 2

section .text
global solution

; solution walks until it can't move, or has moved 3 times.
solution:
    push rbx
    mov ebx, 0
.loop: call can_move
    test eax, eax
    jz .done
    call move
    mov edi, ebx
    call double                 ; eax is twice ebx
    add ebx, 1
    cmp ebx, 3
    jl .loop
.done:
    mov [moves], ebx
    mov qword [pair + 8], 5
    mov [rsp - 8], rbx          ; the red zone keeps its value
    mov al, 7
    mov rcx, [rsp - 8]
    pop rbx
    ret

double:
    lea eax, [rdi + rdi]
    ret
