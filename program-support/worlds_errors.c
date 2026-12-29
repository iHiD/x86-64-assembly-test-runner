// Linked into every program that bin/build-program.sh builds.
// If the program crashes, this writes what happened to the file named by PROGRAM_CRASH_REPORT,
// and bin/run-program.sh turns the report into error events for the caller.
//
// The report has one fact on each line. Addresses are offsets into the program file, as addr2line reads them:
//   signal SIGSEGV
//   message Segmentation fault at address 0x0
//   line 16                (the traced line that was running, when the program traces its lines)
//   pc 0x1178              (the instruction that crashed)
//   stack 0x11a5 0x1180    (a return address on the stack, just past a call in the program's code, and what the call called)
//
// A word on the stack counts as a return address if the bytes before it are a call instruction.
// For a direct call (`call read_nothing`) the report also gives the address it called, and 0 for a call through a register.
// bin/program-errors.sh uses those addresses to pass over old return addresses left on the stack.
//
// The handler ends the program itself with _exit.

#define _GNU_SOURCE

#include <fcntl.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <ucontext.h>
#include <unistd.h>

// When the program traces its lines, these come from the tracer.
extern int __worlds_current_line __attribute__((weak));
extern void __worlds_trace_flush(void) __attribute__((weak));

// The linker puts these at the start of the program and at the end of its code.
extern char __executable_start[], etext[];

static int report = -1;
static char alternate_stack[65536];
// Writing a word into this pipe tells whether it can be read, without a second crash.
static int probe[2] = {-1, -1};

static const struct {
   int number;
   const char *name;
   const char *message;
} signals[] = {
   {SIGSEGV, "SIGSEGV", "Segmentation fault"},
   {SIGBUS, "SIGBUS", "Bus error"},
   {SIGILL, "SIGILL", "Illegal instruction"},
   {SIGTRAP, "SIGTRAP", "Trace or breakpoint trap"},
   {SIGFPE, "SIGFPE", "Floating point exception"},
};

static void put(const char *text)
{
   size_t length = strlen(text);
   while (length > 0) {
      ssize_t written = write(report, text, length);
      if (written <= 0)
         return;
      text += written;
      length -= (size_t)written;
   }
}

static int in_code(uintptr_t address)
{
   return address > (uintptr_t)__executable_start && address < (uintptr_t)etext;
}

static unsigned long offset(uintptr_t address)
{
   return (unsigned long)(address - (uintptr_t)__executable_start);
}

static int readable(const void *address, size_t size)
{
   char copy[16];
   if (probe[0] < 0 || write(probe[1], address, size) != (ssize_t)size)
      return 0;
   return read(probe[0], copy, size) == (ssize_t)size;
}

// The address a return address's call went to: the target of `call <label>` (e8 and 4 bytes),
// 0 for a call through a register or memory (ff /2), and 1 if the bytes before it are no call.
static uintptr_t called_by(uintptr_t return_address)
{
   const unsigned char *code = (const unsigned char *)return_address;
   if (!in_code(return_address - 7))
      return 1;
   if (code[-5] == 0xe8) {
      int32_t distance;
      memcpy(&distance, code - 5 + 1, 4);
      return return_address + (uintptr_t)(intptr_t)distance;
   }
   for (int length = 2; length <= 7; length++)
      if (code[-length] == 0xff && (code[-length + 1] >> 3 & 7) == 2)
         return 0;
   return 1;
}

static void put_stack(uintptr_t sp)
{
   char text[80];
   int found = 0;
   for (uintptr_t *word = (uintptr_t *)sp; found < 32 && word < (uintptr_t *)sp + 2048; word++) {
      if (!readable(word, sizeof *word))
         return;
      uintptr_t address = *word;
      if (!in_code(address))
         continue;
      uintptr_t target = called_by(address);
      if (target == 1)
         continue;
      if (target && in_code(target))
         snprintf(text, sizeof text, "stack %#lx %#lx\n", offset(address), offset(target));
      else
         snprintf(text, sizeof text, "stack %#lx 0\n", offset(address));
      put(text);
      found++;
   }
}

static void on_crash(int number, siginfo_t *info, void *context)
{
   const ucontext_t *machine = context;
   const char *name = "signal", *message = "The program crashed";
   char text[160];

   if (__worlds_trace_flush)
      __worlds_trace_flush();

   for (size_t i = 0; i < sizeof signals / sizeof signals[0]; i++) {
      if (signals[i].number == number) {
         name = signals[i].name;
         message = signals[i].message;
      }
   }
   if (number == SIGFPE && info->si_code == FPE_INTDIV)
      message = "Division by zero";
   else if (number == SIGFPE && info->si_code == FPE_INTOVF)
      message = "The result of a division is too large for its register";

   snprintf(text, sizeof text, "signal %s\n", name);
   put(text);
   if (number == SIGSEGV || number == SIGBUS)
      snprintf(text, sizeof text, "message %s at address 0x%lx\n", message, (unsigned long)info->si_addr);
   else
      snprintf(text, sizeof text, "message %s\n", message);
   put(text);
   if (&__worlds_current_line && __worlds_current_line > 0) {
      snprintf(text, sizeof text, "line %d\n", __worlds_current_line);
      put(text);
   }
   uintptr_t pc = (uintptr_t)machine->uc_mcontext.gregs[REG_RIP];
   if (in_code(pc)) {
      snprintf(text, sizeof text, "pc %#lx\n", offset(pc));
      put(text);
   }
   put_stack((uintptr_t)machine->uc_mcontext.gregs[REG_RSP]);
   _exit(128 + number);
}

__attribute__((constructor)) static void catch_crashes(void)
{
   const char *path = getenv("PROGRAM_CRASH_REPORT");
   if (!path || (report = open(path, O_WRONLY | O_TRUNC | O_CLOEXEC)) < 0)
      return;

   if (pipe2(probe, O_CLOEXEC | O_NONBLOCK) < 0)
      probe[0] = probe[1] = -1;

   // A crash from a stack that has run out needs a stack of its own.
   stack_t stack = {.ss_sp = alternate_stack, .ss_size = sizeof alternate_stack};
   sigaltstack(&stack, NULL);

   struct sigaction action;
   memset(&action, 0, sizeof action);
   action.sa_sigaction = on_crash;
   action.sa_flags = SA_SIGINFO | SA_ONSTACK;
   sigemptyset(&action.sa_mask);
   for (size_t i = 0; i < sizeof signals / sizeof signals[0]; i++)
      sigaction(signals[i].number, &action, NULL);
}
