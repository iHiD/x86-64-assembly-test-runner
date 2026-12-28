#!/usr/bin/env sh

# Synopsis:
# Send a program's errors to the caller as error_raised and error_frame_added events.

# Usage:
# program-errors.sh compile <build-output-file>
#   Sends one event for each error from the assembler, the compiler or the linker.
#   Run it in the program's folder, so it can read the object files that the linker names.
# program-errors.sh functions <program-dir>
#   Writes program.functions, which names the function that each line of main.asm is in.
# program-errors.sh crash <program-dir> <crash-report-file>
#   Sends the signal that stopped the program, and the places in main.asm that were running.
#   program-support/worlds_errors.c writes the report.

# Environment:
# INTEROP_CALLS is the path of the pipe the events are written to.

# Each field of an event has its tabs, new lines, carriage returns and backslashes escaped.
escape='
function escape(field) {
    gsub(/\\/, "\\\\", field)
    gsub(/\t/, "\\t", field)
    gsub(/\r/, "\\r", field)
    gsub(/\n/, "\\n", field)
    return field
}
'

send() {
    if [ -n "${INTEROP_CALLS:-}" ]; then
        cat >> "${INTEROP_CALLS}"
    else
        cat > /dev/null
    fi
}

# The linker gives no line when an instruction uses an address that a position-independent program can't hold,
# such as `mov eax, [x]` without `default rel`. The object file's relocations and line table find it.
# Prints one line for each such error: the object file, the relocation, the symbol and the line in main.asm.
pie_lines() {
    sed -n "s/^.*ld: \([^ :]*\.o\): relocation \([A-Z0-9_]*\) against \`\([^']*\)' can not be used when making a PIE object.*/\1 \2 \3/p" "$1" |
        while read -r object relocation symbol; do
            offset=$(objdump -r -j .text "${object}" 2> /dev/null |
                awk -v type="${relocation}" -v symbol="${symbol}" '$2 == type && ($3 == symbol || index($3, symbol "+") == 1 || index($3, symbol "-") == 1) { print "0x" $1; exit }')
            [ -n "${offset}" ] || continue
            line=$(addr2line -e "${object}" -j .text "${offset}" 2> /dev/null | sed -n 's/^.*main\.asm:\([0-9]*\).*/\1/p')
            printf '%s %s %s %s\n' "${object}" "${relocation}" "${symbol}" "${line}"
        done
}

# NASM writes `main.asm:5: error: <message>`, and `main.asm:7: ... from macro `bump' defined here`
# after an error in a macro. It stops after the first pass that has errors.
# gcc writes `maze.c:3:7: error: <message>`.
# The linker writes `main.asm:9:(.text+0x8): undefined reference to 'bar'` when it knows the line,
# and `<path>/ld: <message>` when it doesn't.
compile_errors() {
    pie=$(pie_lines "$1")
    awk -v pie="${pie}" "${escape}"'
    BEGIN {
        count = split(pie, entries, "\n")
        for (i = 1; i <= count; i++) {
            split(entries[i], parts, " ")
            pie_line[parts[2] " " parts[3]] = parts[4]
        }
    }
    function finish() {
        if (message == "") return
        printf "@error_raised\t%s\t%s\t\t%s", kind, line, escape(message)
        if (file != "") printf "\tfile\t%s", escape(file)
        if (column != "") printf "\tstart_column\t%s", column
        printf "\traw\t%s\n", escape(raw)
        for (i = 1; i <= frames; i++) printf "@error_frame_added\t%s\t%s\t%s\n", frame_line[i], escape(frame_file[i]), escape(frame_name[i])
        sent = 1
        message = ""
        frames = 0
    }
    function place(text,    parts, name) {
        split(text, parts, ":")
        name = parts[1]
        sub(/.*\//, "", name)
        return name
    }
    function short(text) { sub(/^[^ :]*\//, "", text); return text }
    # A message about how a line is written is a syntax error. Others, such as an unknown symbol, are compile errors.
    function kind_of(text) {
        return text ~ /syntax error|expected|unterminated|unmatched|missing/ ? "syntax" : "compile"
    }
    { all = all (NR > 1 ? "\n" : "") $0 }
    /^collect2: / || /: in function [`'"'"']/ || /: warning: / || /failed to set dynamic section sizes/ { finish(); next }
    match($0, /^[^: ]+:[0-9]+: \.\.\. from macro [`'"'"'][^`'"'"']*[`'"'"'] defined here/) {
        if (message == "") next
        raw = raw "\n" short($0)
        frames++
        split($0, parts, ":")
        frame_line[frames] = parts[2]
        frame_file[frames] = place($0)
        name = $0; sub(/^.*from macro [`'"'"']/, "", name); sub(/[`'"'"'].*$/, "", name)
        frame_name[frames] = name
        next
    }
    match($0, /^[^: ]+:[0-9]+: (error|fatal|panic): /) {
        finish()
        file = place($0); column = ""
        split($0, parts, ":"); line = parts[2]
        message = substr($0, RLENGTH + 1); raw = short($0)
        kind = kind_of(message)
        next
    }
    match($0, /^[^: ]+:[0-9]+:[0-9]+: (fatal )?error: /) {
        finish()
        file = place($0)
        split($0, parts, ":"); line = parts[2]; column = parts[3]
        message = substr($0, RLENGTH + 1); raw = short($0)
        kind = "compile"
        next
    }
    match($0, /^[^: ]+:[0-9]+:\([^)]*\): /) {
        finish()
        file = place($0); column = ""
        split($0, parts, ":"); line = parts[2]
        message = substr($0, RLENGTH + 1); raw = short($0)
        kind = "compile"
        next
    }
    match($0, /^[^ ]*ld: /) {
        finish()
        file = ""; line = ""; column = ""
        message = substr($0, RLENGTH + 1); raw = short($0)
        sub(/^[^ ]*\.o: /, "", message)
        kind = "compile"
        if (match(message, /^relocation [A-Z0-9_]+ against [`][^'"'"']*['"'"']/)) {
            text = substr(message, 12, RLENGTH - 11)
            relocation = text; sub(/ .*/, "", relocation)
            symbol = text; sub(/^[^`]*`/, "", symbol); sub(/'"'"'$/, "", symbol)
            if (pie_line[relocation " " symbol] != "") { line = pie_line[relocation " " symbol]; file = "main.asm" }
        }
        next
    }
    match($0, /^nasm: (error|fatal): /) {
        finish()
        file = ""; line = ""; column = ""
        message = substr($0, RLENGTH + 1); raw = $0
        kind = "compile"
        next
    }
    END {
        finish()
        if (!sent && all != "") printf "@error_raised\tcompile\t\t\t%s\traw\t%s\n", escape(all), escape(all)
    }' "$1" | send
}

# A label starts a function if the file makes it global or calls it with call.
# Each line of program.functions is the line a function starts on, and its name.
functions() {
    if [ ! -f "$1/main.asm" ]; then
        : > "$1/program.functions"
        return
    fi
    awk '
    function code(text) { sub(/;.*/, "", text); return text }
    FNR == NR {
        text = code($0)
        if (match(text, /^[ \t]*global[ \t]+/)) {
            rest = substr(text, RLENGTH + 1)
            count = split(rest, names, /[ \t]*,[ \t]*/)
            for (i = 1; i <= count; i++) { name = names[i]; sub(/[: \t].*/, "", name); if (name != "") is_function[name] = 1 }
        }
        if (match(text, /(^|[ \t:])call[ \t]+[A-Za-z_.?$@][A-Za-z0-9_.?$@#~]*/)) {
            name = substr(text, RSTART, RLENGTH); sub(/^.*call[ \t]+/, "", name)
            is_function[name] = 1
        }
        next
    }
    {
        text = code($0)
        if (match(text, /^[ \t]*[A-Za-z_.?$@][A-Za-z0-9_.?$@#~]*:/)) {
            name = substr(text, RSTART, RLENGTH); sub(/^[ \t]*/, "", name); sub(/:$/, "", name)
        } else if (match(text, /^[A-Za-z_.?$@][A-Za-z0-9_.?$@#~]*/)) {
            name = substr(text, RSTART, RLENGTH)
        } else {
            next
        }
        if (name in is_function) print FNR "\t" name
    }' "$1/main.asm" "$1/main.asm" > "$1/program.functions"
}

# Each address in the report becomes a place: its line in main.asm and the function it is in.
# A return address is just past the call, so the place of the byte before it is looked up.
crash_errors() {
    program_dir=$1
    report=$2
    addresses=$(awk '
        function value(text,    result, i) {
            text = tolower(text); sub(/^0x/, "", text); result = 0
            for (i = 1; i <= length(text); i++) result = result * 16 + index("0123456789abcdef", substr(text, i, 1)) - 1
            return result
        }
        $1 == "pc" { print $2 }
        $1 == "stack" { printf "%#x\n", value($2) - 1; print ($3 == "0" ? "0x0" : $3) }' "${report}")
    places=$(mktemp)
    if [ -n "${addresses}" ]; then
        # shellcheck disable=SC2086
        addr2line -e "${program_dir}/program" ${addresses} > "${places}" 2> /dev/null
    fi
    touch "${program_dir}/program.functions"
    awk "${escape}"'
    FILENAME == ARGV[1] { function_at[$1] = $2; next }
    FILENAME == ARGV[2] {
        if ($1 == "signal") signal = $2
        else if ($1 == "message") { message = $0; sub(/^message /, "", message) }
        else if ($1 == "line") traced_line = $2
        else if ($1 == "pc") kinds[++count] = "pc"
        else if ($1 == "stack") { kinds[++count] = "stack"; kinds[++count] = "target" }
        next
    }
    {
        file = $0; sub(/:[^:]*$/, "", file); sub(/.*\//, "", file)
        line = $0; sub(/.*:/, "", line); sub(/ .*/, "", line)
        place = ++places
        if (file == "main.asm" && line + 0 > 0) place_line[place] = line + 0
    }
    function function_of(line,    l) {
        for (l = line; l > 0; l--) if (l in function_at) return function_at[l]
        return ""
    }
    END {
        # The crashing instruction comes first, then each call on the stack that is in main.asm.
        # Once there is a frame, a call counts only if it called the function of the frame before it,
        # so old return addresses left on the stack are passed over.
        for (i = 1; i <= places; i++) {
            if (!(i in place_line) || kinds[i] == "target") continue
            name = function_of(place_line[i])
            if (kinds[i] == "stack" && frames > 0) {
                target = (i + 1 in place_line) ? function_of(place_line[i + 1]) : ""
                if (target != frame_function[frames]) continue
            }
            frames++
            frame_line[frames] = place_line[i]
            frame_function[frames] = name
        }
        line = traced_line != "" ? traced_line : (frames > 0 ? frame_line[1] : "")
        printf "@error_raised\truntime\t%s\t%s\t%s", line, signal, escape(message)
        if (line != "") printf "\tfile\tmain.asm"
        printf "\n"
        for (i = 1; i <= frames; i++) printf "@error_frame_added\t%s\tmain.asm\t%s\n", frame_line[i], escape(frame_function[i])
    }' "${program_dir}/program.functions" "${report}" "${places}" | send
    rm "${places}"
}

case "$1" in
    compile) compile_errors "$2" ;;
    functions) functions "$2" ;;
    crash) crash_errors "$2" "$3" ;;
    *)
        echo "usage: bin/program-errors.sh compile <build-output-file> | functions <program-dir> | crash <program-dir> <crash-report-file>" >&2
        exit 1
        ;;
esac
