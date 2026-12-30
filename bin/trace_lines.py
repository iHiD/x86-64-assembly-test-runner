# Synopsis:
# Write a copy of the student's main.asm with the tables that the tracer needs, for bin/build-program.sh.

# Usage:
# python3 bin/trace_lines.py main.asm <symbols file> <results file> <lines file> > traced.asm
# The symbols file is the output of `nm main.o`, for the labels the student's code defines.
# Each line of the results file is a world function's name and what it returns: void, w or x.

# Output:
# The student's main.asm unchanged, so every instruction keeps its address and line,
# then two tables for program-support/worlds_trace.c, in data sections after all the student's code:
# __worlds_lines, with the registers each line names and how, whether it calls out of main.asm and whether it sets the flags,
# and __worlds_data, with each label in a data section that has numbers after it.
# The lines file lists each instruction line, one number on each line, for the line table that the step handler reads.
# A line that uses a macro defined in main.asm is one line, and the macro's own lines aren't listed.

import re
import sys

NO_CALL, CALL_WITHOUT_RESULT, CALL_WITH_RESULT_IN_EAX, CALL_WITH_RESULT_IN_RAX, CALLS_INSIDE_MACRO = 0, 1, 2, 3, 4

# How a line names a register, as kept in 4 bits for each register in __worlds_lines.
# A register the line doesn't name is shown with its 64-bit name.
NAMED_64, NAMED_32, NAMED_16, NAMED_8, NAMED_8_HIGH = 5, 4, 3, 2, 1
# Which way of naming wins when a line names a register more than one way.
RANK = {NAMED_64: 5, NAMED_32: 4, NAMED_16: 3, NAMED_8: 2, NAMED_8_HIGH: 1}

# The registers in the order of the frame that __worlds_trace_entry saves.
REGISTERS = ["rax", "rbx", "rcx", "rdx", "rsi", "rdi", "rbp", "rsp"] + ["r%d" % n for n in range(8, 16)]


def register_names():
    names = {}
    for number, name in enumerate(REGISTERS):
        names[name] = (number, NAMED_64)
        if number < 8:
            base = name[1:]
            names["e" + base] = (number, NAMED_32)
            names[base] = (number, NAMED_16)
            if base.endswith("x"):
                names[base[0] + "l"] = (number, NAMED_8)
                names[base[0] + "h"] = (number, NAMED_8_HIGH)
            else:
                names[base + "l"] = (number, NAMED_8)
        else:
            names[name + "d"] = (number, NAMED_32)
            names[name + "w"] = (number, NAMED_16)
            names[name + "b"] = (number, NAMED_8)
            names[name + "l"] = (number, NAMED_8)
    return names


REGISTER_NAMES = register_names()

DIRECTIVES = {
    "section", "segment", "global", "extern", "common", "static", "default", "bits", "use16", "use32", "use64",
    "cpu", "float", "org", "absolute", "required", "align", "alignb", "sectalign", "struc", "endstruc", "istruc",
    "at", "iend", "incbin", "warning", "gprefix", "gpostfix", "lprefix", "lpostfix", "debug", "list",
}
DATA_WIDTHS = {"db": 1, "dw": 2, "dd": 4, "dq": 8, "dt": 10, "do": 16, "dy": 32, "dz": 64}
RESERVE_WIDTHS = {"resb": 1, "resw": 2, "resd": 4, "resq": 8, "rest": 10, "reso": 16, "resy": 32, "resz": 64}
PREFIXES = {"lock", "rep", "repe", "repz", "repne", "repnz", "bnd", "notrack", "xacquire", "xrelease",
            "o16", "o32", "o64", "a16", "a32", "a64"}
OPERAND_WORDS = {"near", "far", "short", "byte", "word", "dword", "qword", "tword", "oword", "yword", "zword",
                 "rel", "abs", "wrt", "strict", "ptr"}
CONDITIONS = "o no b c nae nb nc ae e z ne nz be na nbe a s ns p pe np po l nge nl ge le ng nle g".split()
JUMPS = {"jmp"} | {"j" + condition for condition in CONDITIONS} | {"jcxz", "jecxz", "jrcxz", "loop", "loope", "loopne", "loopz", "loopnz"}
SETS_FLAGS = {
    "cmp", "test", "add", "adc", "sub", "sbb", "inc", "dec", "neg", "and", "or", "xor", "andn",
    "shl", "shr", "sal", "sar", "rol", "ror", "rcl", "rcr", "shld", "shrd", "mul", "imul", "div", "idiv",
    "bt", "btc", "btr", "bts", "bsf", "bsr", "popcnt", "lzcnt", "tzcnt", "blsi", "blsmsk", "blsr", "bextr",
    "cmpxchg", "cmpxchg8b", "cmpxchg16b", "xadd", "comiss", "comisd", "ucomiss", "ucomisd", "ptest",
    "stc", "clc", "cmc", "sahf", "popf", "popfq", "cmpsb", "cmpsw", "cmpsd", "cmpsq", "scasb", "scasw",
    "scasd", "scasq", "aaa", "aas", "daa", "das", "adcx", "adox",
}
IDENTIFIER = r"[A-Za-z_.?$@][A-Za-z0-9_.?$@#~]*"


def code_of(text):
    """The text of a line up to its comment, keeping strings whole."""
    quote = None
    i = 0
    while i < len(text):
        c = text[i]
        if quote:
            if c == "\\" and quote == "`":
                i += 2
                continue
            if c == quote:
                quote = None
        elif c in "'\"`":
            quote = c
        elif c == ";":
            return text[:i]
        i += 1
    return text


def words_of(text):
    return re.findall(r"[A-Za-z0-9_.?$@#~]+|\S", text)


def number_of(text):
    text = text.strip()
    try:
        return int(text, 0)
    except ValueError:
        return None


def next_line(number):
    """A directive that gives the line after it this number, and counts on by one from there.
    NASM 3.01 adds the step once before the next line, so `%line 4+1` makes the next line 5."""
    return "%%line %d+1 main.asm" % (number - 1)


def read_symbols(path):
    symbols = set()
    with open(path) as file:
        for line in file:
            parts = line.split()
            # A defined symbol has an address first, and `U` marks one defined elsewhere.
            if len(parts) == 3:
                symbols.add(parts[2])
    return symbols


def read_results(path):
    results = {}
    with open(path) as file:
        for line in file:
            parts = line.split()
            if len(parts) == 2:
                results[parts[0]] = parts[1]
    return results


class Rewriter:
    def __init__(self, symbols, results):
        self.symbols = symbols
        self.results = results
        self.section = "text"
        self.macro_depth = 0
        # Each macro defined in main.asm, and whether its body calls out or sets the flags.
        self.macros = {}
        self.macro = None
        self.in_struc = False
        self.base_label = ""
        self.lines = []
        self.data = []
        self.pending = []

    def full_name(self, name):
        if name.startswith(".") and not name.startswith(".."):
            return self.base_label + name
        return name

    def is_label(self, name):
        return self.full_name(name) in self.symbols

    def note_label(self, name):
        if not name.startswith("."):
            self.base_label = name

    def set_section(self, rest):
        parts = rest.replace(",", " ").split()
        if not parts:
            return
        name = parts[0].lower()
        attributes = [part.lower() for part in parts[1:]]
        if name.startswith(".text") or name in (".init", ".fini") or "exec" in attributes:
            self.section = "text"
        else:
            self.section = "data"

    def follow_preprocessor(self, statement):
        words = statement.split()
        word = words[0].lower()
        if word in ("%macro", "%imacro", "%rmacro", "%irmacro"):
            self.macro_depth += 1
            if self.macro_depth == 1 and len(words) > 1:
                name = words[1] if word in ("%macro", "%rmacro") else words[1].lower()
                self.macro = self.macros[name] = {"calls": False, "flags": False}
        elif word in ("%endmacro", "%endm"):
            self.macro_depth = max(0, self.macro_depth - 1)
            if self.macro_depth == 0:
                self.macro = None

    def note_macro_line(self, code):
        for word in re.findall(r"[A-Za-z0-9_]+", code.lower()):
            if word in ("call", "syscall", "sysenter", "int") or word in JUMPS and word != "jmp":
                self.macro["calls"] = True
            if word in SETS_FLAGS:
                self.macro["flags"] = True

    def follow_directive(self, word, rest):
        if word in ("section", "segment"):
            self.set_section(rest)
        elif word == "absolute":
            self.section = "absolute"
        elif word == "struc":
            self.in_struc = True
        elif word == "endstruc":
            self.in_struc = False

    def call_kind(self, target):
        kind = self.results.get(target)
        if kind == "void":
            return CALL_WITHOUT_RESULT
        if kind == "w":
            return CALL_WITH_RESULT_IN_EAX
        return CALL_WITH_RESULT_IN_RAX

    def instruction_call(self, mnemonic, operands):
        if mnemonic in ("syscall", "sysenter", "int"):
            return CALL_WITH_RESULT_IN_RAX
        if mnemonic != "call" and mnemonic not in JUMPS:
            return NO_CALL
        if "[" in operands:
            return CALL_WITH_RESULT_IN_RAX
        targets = [word for word in re.findall(IDENTIFIER, operands) if word.lower() not in OPERAND_WORDS]
        if not targets or targets[0].startswith(".."):
            return NO_CALL if mnemonic != "call" else CALL_WITH_RESULT_IN_RAX
        target = targets[0]
        if target.lower() in REGISTER_NAMES:
            return CALL_WITH_RESULT_IN_RAX
        if self.is_label(target) or target == "$":
            return NO_CALL
        return self.call_kind(target)

    def named_registers(self, operands):
        widths = {}
        for word in re.findall(r"[A-Za-z0-9_]+", operands):
            found = REGISTER_NAMES.get(word.lower())
            if not found:
                continue
            number, named = found
            if number not in widths or RANK[named] > RANK[widths[number]]:
                widths[number] = named
        mask = 0
        for number, named in widths.items():
            mask |= named << (4 * number)
        return mask

    def note_data(self, word, operands, times):
        if not self.pending:
            return
        width = count = None
        is_float = 0
        if word in DATA_WIDTHS and DATA_WIDTHS[word] <= 8:
            values = [value.strip() for value in operands.split(",")]
            if all(value and value[0] not in "'\"`" for value in values):
                width = DATA_WIDTHS[word]
                count = len(values)
                if word in ("dd", "dq") and any(re.match(r"^[-+]?(\d+\.\d*|\d*\.\d+|\d+[eE][-+]?\d+)", value) or "__float" in value.lower() or "__?float" in value.lower() for value in values):
                    is_float = 1
        elif word in RESERVE_WIDTHS and RESERVE_WIDTHS[word] <= 8:
            reserved = number_of(operands)
            if reserved is not None and reserved > 0:
                width = RESERVE_WIDTHS[word]
                count = reserved
        if width and count and times is not None:
            count *= times
        if width and count:
            for name in self.pending:
                self.data.append((self.full_name(name), name, width, min(count, 16), is_float))
        self.pending = []

    def rewrite(self, number, group):
        """Returns the lines to write for one statement of main.asm, which a \\ at the end of a line can carry over several lines."""
        last = number + len(group) - 1
        result = self.rewrite_statement(number, group)
        if len(group) > 1 and not result[-1].startswith("%line"):
            result.append(next_line(last + 1))
        return result

    def rewrite_statement(self, number, group):
        text = group[0]
        pieces = []
        for line in group:
            piece = code_of(line).rstrip()
            pieces.append(piece[:-1] if piece.endswith("\\") else piece)
        code = " ".join(pieces)
        stripped = code.strip()
        if not stripped:
            return list(group)

        if stripped.startswith("%"):
            self.follow_preprocessor(stripped)
            if self.macro_depth > 0:
                return list(group)
            # The preprocessor skips a %line in a branch of %if that doesn't run,
            # so each directive is followed by one that puts the count right again.
            return list(group) + [next_line(number + len(group))]
        if self.macro_depth > 0:
            if self.macro is not None:
                self.note_macro_line(stripped)
            return list(group)

        rest = stripped
        labels = []
        match = re.match(r"(" + IDENTIFIER + r")\s*:(?!:)", rest)
        if match:
            labels.append(match.group(1))
            rest = rest[match.end():].strip()
        else:
            words = rest.split(None, 1)
            first = words[0]
            second = words[1].split(None, 1)[0].lower() if len(words) > 1 else ""
            if re.fullmatch(IDENTIFIER, first) and (self.is_label(first) or second in DATA_WIDTHS or second in RESERVE_WIDTHS or second == "equ") and first.lower() not in DIRECTIVES and first.lower() not in PREFIXES and first.lower() != "times":
                labels.append(first)
                rest = words[1].strip() if len(words) > 1 else ""

        if rest.lower().startswith("equ") and (len(rest) == 3 or not rest[3].isalnum()):
            return list(group)
        for label in labels:
            self.note_label(label)
            if self.section != "text" and not self.in_struc:
                self.pending.append(label)

        if rest.startswith("["):
            inside = rest.strip("[]").strip()
            if inside:
                parts = inside.split(None, 1)
                self.follow_directive(parts[0].lower(), parts[1] if len(parts) > 1 else "")
            return list(group)
        if not rest:
            return list(group)

        parts = rest.split(None, 1)
        word = parts[0].lower()
        operands = parts[1] if len(parts) > 1 else ""
        times = None
        if word == "times":
            # times <count> <statement>
            match = re.match(r"(\S+)\s+(.*)", operands)
            if match:
                times = number_of(match.group(1))
                inner = match.group(2).split(None, 1)
                word = inner[0].lower()
                operands = inner[1] if len(inner) > 1 else ""

        if word in DIRECTIVES:
            self.follow_directive(word, operands)
            return list(group)
        if word in DATA_WIDTHS or word in RESERVE_WIDTHS:
            if self.section == "data" and not self.in_struc:
                self.note_data(word, operands, times)
            return list(group)
        self.pending = []
        if self.section != "text" or self.in_struc:
            return list(group)

        while word in PREFIXES:
            parts = operands.split(None, 1)
            if not parts:
                break
            word = parts[0].lower()
            operands = parts[1] if len(parts) > 1 else ""

        macro = self.macros.get(parts[0]) or self.macros.get(parts[0].lower())
        if macro:
            call = CALLS_INSIDE_MACRO if macro["calls"] else NO_CALL
            flags = int(macro["flags"])
        else:
            call = self.instruction_call(word, operands)
            flags = int(word in SETS_FLAGS)
        self.lines.append((number, self.named_registers(rest), call, flags))

        result = []
        if labels:
            # The label stays above the trace, so a jump to it runs the trace.
            label_end = text.index(labels[0]) + len(labels[0])
            colon = text.find(":", label_end)
            label = text[:label_end]
            if colon >= 0 and text[label_end:colon].strip() == "":
                label_end = colon + 1
                label = text[:label_end]
            else:
                # A label alone on its line needs its colon.
                label += ":"
            result.append("%%line %d+0 main.asm" % number)
            result.append(label)
            result.append("__worlds_line %d" % number)
            result.append(" " * label_end + text[label_end:])
        else:
            result.append("%%line %d+0 main.asm" % number)
            result.append("__worlds_line %d" % number)
            result.append(text)
        result.extend(group[1:])
        result.append(next_line(number + len(group)))
        return result

    def tables(self):
        out = ["", "section .data", "align 8", "global __worlds_lines", "__worlds_lines:"]
        for number, mask, call, flags in self.lines:
            out.append("        dd %d, %d, %d, 0" % (number, call, flags))
            out.append("        dq 0x%x" % mask)
        out.append("        dd 0, 0, 0, 0")
        out.append("        dq 0")
        out.append("global __worlds_data")
        out.append("__worlds_data:")
        for i, (full, name, width, count, is_float) in enumerate(self.data):
            out.append("        dq %s, __worlds_name_%d" % (full, i))
            out.append("        dd %d, %d, %d, 0" % (width, count, is_float))
        out.append("        dq 0, 0")
        out.append("        dd 0, 0, 0, 0")
        out.append("section .rodata")
        for i, (full, name, width, count, is_float) in enumerate(self.data):
            out.append("__worlds_name_%d: db \"%s\", 0" % (i, name))
        return out


def main():
    source, symbols_path, results_path, lines_path = sys.argv[1:5]
    rewriter = Rewriter(read_symbols(symbols_path), read_results(results_path))
    with open(source, newline="") as file:
        text = file.read()
    physical = text.split("\n")
    if physical and physical[-1] == "":
        physical.pop()

    # The rewrite is only read for its tables: the copy keeps the student's code as it is.
    number = 1
    while number <= len(physical):
        # A line that ends with \ goes on into the next one, and they are read together.
        last = number
        while code_of(physical[last - 1]).rstrip().endswith("\\") and last < len(physical):
            last += 1
        rewriter.rewrite(number, [line.rstrip("\r") for line in physical[number - 1:last]])
        number = last + 1
    sys.stdout.write(text if text.endswith("\n") or not text else text + "\n")
    sys.stdout.write("\n".join(rewriter.tables()) + "\n")
    with open(lines_path, "w") as file:
        for line, _, _, _ in rewriter.lines:
            file.write("%d\n" % line)


if __name__ == "__main__":
    main()
