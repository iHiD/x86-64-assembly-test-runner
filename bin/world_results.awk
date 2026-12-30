# Synopsis:
# List what each C function in a program's .c files returns, for bin/trace_lines.py.

# Usage:
# awk -f bin/world_results.awk *.c > results

# Output:
# One line for each function defined or declared at the start of a line: its name, then
# `void` if it returns nothing, `w` if it returns a number or a boolean (in eax), or `x` if it returns a pointer or a 64-bit number (in rax).
# A function that returns anything else, such as a double, is left out.

/^[A-Za-z_]/ && /\(/ && !/^(typedef|return|if|for|while|switch|struct [A-Za-z_]+ *\{)/ {
    head = $0
    gsub(/__attribute__ *\(\([^)]*\)\)/, "", head)
    sub(/\(.*/, "", head)
    gsub(/\*/, " * ", head)
    count = split(head, words, " ")
    if (count < 2) next
    name = words[count]
    if (name !~ /^[A-Za-z_][A-Za-z0-9_]*$/) next
    type = ""
    for (i = 1; i < count; i++) type = type " " words[i]
    if (type ~ /\*/ || type ~ /(long|size_t|int64_t|uint64_t|intptr_t|uintptr_t)/) print name " x"
    else if (type ~ /(^| )void( |$)/) print name " void"
    else if (type ~ /(int|bool|_Bool|char|short|unsigned|int32_t|uint32_t|int16_t|uint16_t|int8_t|uint8_t)/) print name " w"
}
