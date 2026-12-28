; bin/build-program.sh includes this file before the traced copy of main.asm, with nasm -p.
; bin/trace_lines.py puts `__worlds_line <line>` on its own line before each instruction in main.asm,
; and %line directives keep every line of main.asm at its own number.
;
; The macro steps past the 128 bytes below rsp (the red zone), where the student's code may keep data,
; pushes the line and calls __worlds_trace_entry, which saves every register and the flags.
; lea, push and call leave the flags alone, and __worlds_trace_entry drops the line with `ret 8`.
;
; .nolist gives the macro's instructions the line that calls it in the program's debug information.

extern __worlds_trace_entry

%macro __worlds_line 1.nolist
        lea     rsp, [rsp - 128]
        push    %1
        call    __worlds_trace_entry
        lea     rsp, [rsp + 128]
%endmacro
