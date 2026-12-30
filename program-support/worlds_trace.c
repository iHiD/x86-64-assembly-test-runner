// Linked into the traced copy of the student's program that bin/build-program.sh builds.
// The SIGTRAP handler in worlds_step.c calls __worlds_trace before each instruction line of main.asm runs,
// with a copy of every register.
//
// The tracer sends @line_started for the line, after @variable_changed for each register and data label
// that the line before it changed. So a change is sent with the line that made it,
// before the next line is announced.
//
// Events wait in a buffer, which is sent before each line that calls out of main.asm
// (a world function, the C library or a system call), so the caller reads lines and calls in order.
// It is also sent when the program exits, and by program-support/worlds_errors.c when it crashes.

#define _GNU_SOURCE

#include <inttypes.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

// The registers that the step-through shows when a line changes them.
// The choice is provisional, and this list is the one place to change it.
// A name is one of rax, rbx, rcx, rdx, rsi, rdi, rbp, rsp, r8 to r15, or flags (S, Z, C and O).
// If a line names a register by a smaller part of it, such as eax, ax or al, its change is shown with that name and that part's value.
static const char *const shown_registers[] = {
   "rax", "rbx", "rcx", "rdx", "rsi", "rdi",
   "r8",  "r9",  "r10", "r11", "r12", "r13", "r14", "r15",
   "flags",
};

// A call out of main.asm changes rax, rcx, rdx, rsi, rdi, r8 to r11 and the flags as it likes,
// so after one only its result is shown: nothing for a world function that returns void,
// eax for one that returns a number or a boolean, and rax for the C library and system calls.
// A line that uses one of the student's macros, where the macro calls out, shows only changes to
// the registers a call keeps: rbx, rbp and r12 to r15.
enum call { NO_CALL, CALL_WITHOUT_RESULT, CALL_WITH_RESULT_IN_EAX, CALL_WITH_RESULT_IN_RAX, CALLS_INSIDE_MACRO };

// How a line names each register, as bin/trace_lines.py writes it: 4 bits for each register.
enum named { NOT_NAMED, NAMED_8_HIGH, NAMED_8, NAMED_16, NAMED_32, NAMED_64 };

#define LINE_LIMIT 10000

// One entry for each instruction line of main.asm, written by bin/trace_lines.py at the end of the traced copy.
struct line_info {
   int32_t line;
   int32_t call;
   int32_t sets_flags;
   int32_t unused;
   uint64_t named_registers;
};

// One entry for each label in a data section that has numbers after it, such as `counter: dd 0`.
struct data_label {
   const unsigned char *address;
   const char *name;
   int32_t width;
   int32_t count;
   int32_t is_float;
   int32_t unused;
};

extern const struct line_info __worlds_lines[];
extern const struct data_label __worlds_data[];

// The frame that __worlds_trace_entry saves.
enum { RAX, RBX, RCX, RDX, RSI, RDI, RBP, RSP, R8, R12 = 12, R13, R14, R15, FLAGS, SAVED };

static const uint64_t kept_by_calls = 1 << RBX | 1 << RBP | 1 << R12 | 1 << R13 | 1 << R14 | 1 << R15;

static const char *const names_64[] = {"rax", "rbx", "rcx", "rdx", "rsi", "rdi", "rbp", "rsp",
                                       "r8",  "r9",  "r10", "r11", "r12", "r13", "r14", "r15"};
static const char *const names_32[] = {"eax", "ebx", "ecx", "edx", "esi", "edi", "ebp", "esp",
                                       "r8d", "r9d", "r10d", "r11d", "r12d", "r13d", "r14d", "r15d"};
static const char *const names_16[] = {"ax",  "bx",  "cx",  "dx",  "si",  "di",  "bp",  "sp",
                                       "r8w", "r9w", "r10w", "r11w", "r12w", "r13w", "r14w", "r15w"};
static const char *const names_8[] = {"al",  "bl",  "cl",  "dl",  "sil", "dil", "bpl", "spl",
                                      "r8b", "r9b", "r10b", "r11b", "r12b", "r13b", "r14b", "r15b"};
static const char *const names_8_high[] = {"ah", "bh", "ch", "dh"};

// The flags shown, in the order they are shown: sign, zero, carry and overflow.
static const struct {
   int bit;
   char letter;
} shown_flags[] = {{7, 'S'}, {6, 'Z'}, {0, 'C'}, {11, 'O'}};

int __worlds_current_line;

static FILE *calls;
static int started, stopped, lines_run;
static uint64_t shown;
static const struct line_info **info_by_line;
static int largest_line;
static int last_line;
static uint64_t last_registers[SAVED];
// The flags are sent after each line that sets them (such as cmp), if they differ from the last ones sent.
// After a call out of main.asm, the next line that sets them sends them whatever they are.
static uint64_t last_flags;
static int flags_known;
static unsigned char *last_data;
static size_t data_size;

void __worlds_trace_flush(void)
{
   if (calls)
      fflush(calls);
}

int __worlds_trace_stopped(void)
{
   return stopped;
}

static int register_number(const char *name)
{
   if (strcmp(name, "flags") == 0)
      return FLAGS;
   for (int number = 0; number <= R15; number++)
      if (strcmp(name, names_64[number]) == 0)
         return number;
   return -1;
}

static size_t label_size(const struct data_label *label)
{
   return (size_t)label->width * (size_t)label->count;
}

static void copy_data(void)
{
   unsigned char *copy = last_data;
   for (const struct data_label *label = __worlds_data; label->address; label++) {
      memcpy(copy, label->address, label_size(label));
      copy += label_size(label);
   }
}

static int start(void)
{
   const char *path = getenv("INTEROP_CALLS");
   started = 1;
   if (!path || !(calls = fopen(path, "we")))
      return 0;
   setvbuf(calls, NULL, _IOFBF, 1 << 16);

   for (size_t i = 0; i < sizeof shown_registers / sizeof shown_registers[0]; i++) {
      int number = register_number(shown_registers[i]);
      if (number >= 0)
         shown |= (uint64_t)1 << number;
   }

   for (const struct line_info *info = __worlds_lines; info->line; info++)
      if (info->line > largest_line)
         largest_line = info->line;
   info_by_line = calloc((size_t)largest_line + 1, sizeof *info_by_line);
   if (!info_by_line)
      return 0;
   for (const struct line_info *info = __worlds_lines; info->line; info++)
      info_by_line[info->line] = info;

   for (const struct data_label *label = __worlds_data; label->address; label++)
      data_size += label_size(label);
   last_data = malloc(data_size + 1);
   if (!last_data)
      return 0;
   copy_data();
   return 1;
}

static void send_number(const struct data_label *label, const unsigned char *value)
{
   if (label->is_float && label->width == 4) {
      float number;
      memcpy(&number, value, 4);
      fprintf(calls, "%g", (double)number);
   } else if (label->is_float) {
      double number;
      memcpy(&number, value, 8);
      fprintf(calls, "%g", number);
   } else {
      int64_t number = 0;
      switch (label->width) {
      case 1: number = *(const int8_t *)value; break;
      case 2: { int16_t n; memcpy(&n, value, 2); number = n; break; }
      case 4: { int32_t n; memcpy(&n, value, 4); number = n; break; }
      default: memcpy(&number, value, 8); break;
      }
      fprintf(calls, "%" PRId64, number);
   }
}

// A label with several numbers after it is shown as a list, such as {1, 2, 3}.
static void send_data_changes(void)
{
   unsigned char *copy = last_data;
   for (const struct data_label *label = __worlds_data; label->address; label++) {
      size_t size = label_size(label);
      if (memcmp(copy, label->address, size) != 0) {
         fprintf(calls, "@variable_changed\t%d\t%s\t", last_line, label->name);
         if (label->count > 1)
            fputc('{', calls);
         for (int i = 0; i < label->count; i++) {
            if (i > 0)
               fputs(", ", calls);
            send_number(label, label->address + (size_t)i * (size_t)label->width);
         }
         if (label->count > 1)
            fputc('}', calls);
         fputc('\n', calls);
         memcpy(copy, label->address, size);
      }
      copy += size;
   }
}

static const struct line_info *info_for(int line)
{
   return line >= 1 && line <= largest_line ? info_by_line[line] : NULL;
}

// Values are signed decimal numbers, of the part of the register that the line names.
static void send_register(int number, int named, uint64_t value)
{
   switch (named) {
   case NAMED_32:
      fprintf(calls, "@variable_changed\t%d\t%s\t%" PRId32 "\n", last_line, names_32[number], (int32_t)value);
      break;
   case NAMED_16:
      fprintf(calls, "@variable_changed\t%d\t%s\t%" PRId16 "\n", last_line, names_16[number], (int16_t)value);
      break;
   case NAMED_8:
      fprintf(calls, "@variable_changed\t%d\t%s\t%" PRId8 "\n", last_line, names_8[number], (int8_t)value);
      break;
   case NAMED_8_HIGH:
      fprintf(calls, "@variable_changed\t%d\t%s\t%" PRId8 "\n", last_line, names_8_high[number], (int8_t)(value >> 8));
      break;
   default:
      fprintf(calls, "@variable_changed\t%d\t%s\t%" PRId64 "\n", last_line, names_64[number], (int64_t)value);
   }
}

// The part a line names changes only if its bits do.
static uint64_t part_of(int named, uint64_t value)
{
   switch (named) {
   case NAMED_32: return value & 0xffffffff;
   case NAMED_16: return value & 0xffff;
   case NAMED_8: return value & 0xff;
   case NAMED_8_HIGH: return value >> 8 & 0xff;
   default: return value;
   }
}

static void send_register_changes(const uint64_t *registers)
{
   const struct line_info *last = info_for(last_line);
   uint64_t changes = shown;

   if (last && last->call == CALL_WITHOUT_RESULT)
      changes = 0;
   else if (last && last->call == CALLS_INSIDE_MACRO)
      changes &= kept_by_calls;
   else if (last && last->call != NO_CALL)
      changes &= (uint64_t)1 << RAX;

   // A call's result is sent even when it is the value the register already had.
   int result = last && (last->call == CALL_WITH_RESULT_IN_EAX || last->call == CALL_WITH_RESULT_IN_RAX);
   for (int number = 0; number <= R15; number++) {
      if (!(changes >> number & 1))
         continue;
      int named = last ? (int)(last->named_registers >> (4 * number) & 15) : NOT_NAMED;
      if (number == RAX && last && last->call == CALL_WITH_RESULT_IN_EAX)
         named = NAMED_32;
      else if (number == RAX && last && last->call == CALL_WITH_RESULT_IN_RAX)
         named = NAMED_64;
      if (named == NAMED_8_HIGH && number > RDX)
         named = NOT_NAMED;
      int is_result = result && number == RAX;
      if (!is_result && registers[number] == last_registers[number])
         continue;
      // A register that changed, but not in the part the line names, is shown whole.
      if (!is_result && part_of(named, registers[number]) == part_of(named, last_registers[number]))
         named = NOT_NAMED;
      send_register(number, named, registers[number]);
   }

   uint64_t flags = 0;
   for (size_t i = 0; i < sizeof shown_flags / sizeof shown_flags[0]; i++)
      flags |= (registers[FLAGS] >> shown_flags[i].bit & 1) << i;
   if ((shown >> FLAGS & 1) && last && last->sets_flags && (!flags_known || flags != last_flags)) {
      char text[sizeof shown_flags / sizeof shown_flags[0] + 1];
      for (size_t i = 0; i < sizeof shown_flags / sizeof shown_flags[0]; i++)
         text[i] = flags >> i & 1 ? shown_flags[i].letter : '-';
      text[sizeof text - 1] = '\0';
      fprintf(calls, "@variable_changed\t%d\tflags\t%s\n", last_line, text);
      last_flags = flags;
      flags_known = 1;
   }
   if (last && last->call != NO_CALL)
      flags_known = 0;
}

void __worlds_trace(int line, const uint64_t *registers)
{
   if (!started && !start())
      stopped = 1;
   if (stopped)
      return;

   if (last_line) {
      send_register_changes(registers);
      send_data_changes();
   }

   if (++lines_run > LINE_LIMIT) {
      stopped = 1;
      __worlds_current_line = 0;
      fprintf(calls, "@lines_stopped\t%d\n", line);
      fflush(calls);
      return;
   }

   fprintf(calls, "@line_started\t%d\n", line);
   const struct line_info *info = info_for(line);
   if (info && info->call != NO_CALL)
      fflush(calls);

   memcpy(last_registers, registers, sizeof last_registers);
   last_line = __worlds_current_line = line;
}
