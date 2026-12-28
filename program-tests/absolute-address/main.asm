; Without `default rel`, [count] is an absolute address, which a position-independent program can't hold.
section .data
count: dd 0

section .text
global solution

solution:
    mov eax, [count]
    ret
