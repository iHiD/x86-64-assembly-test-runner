; Linked just after main.o, so this label is where main.asm's code ends.
        section .text
        global  __worlds_code_end
__worlds_code_end:

        section .note.GNU-stack noalloc noexec nowrite progbits
