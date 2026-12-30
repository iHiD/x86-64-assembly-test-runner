; Linked just before main.o, so this label is where main.asm's code starts.
        section .text
        global  __worlds_code_start
__worlds_code_start:

        section .note.GNU-stack noalloc noexec nowrite progbits
