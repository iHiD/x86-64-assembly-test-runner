// Linked into the traced copy of the student's program that bin/build-program.sh builds.
// program-support/worlds_step_start.asm calls __worlds_step_setup, sets the CPU's trap flag and calls solution.
// The CPU then raises a debug exception after each instruction, and Linux sends the program SIGTRAP.
// The handler gets every register in the signal's context, and calls __worlds_trace (in worlds_trace.c)
// when an instruction is the first one of a line of main.asm.
//
// The handler doesn't step through code outside main.asm (world functions, the C library, the PLT),
// because every instruction there would cost a signal. When a step leaves main.asm and the top of the
// stack is a return address into main.asm, the handler writes an int3 at that address and clears the trap flag.
// When the call returns, the int3 sends SIGTRAP again, and the handler puts the byte back and steps on.
// The return address on the stack is left alone, so interop.c still finds the line of each world call.

#define _GNU_SOURCE

#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <ucontext.h>
#include <unistd.h>

#define TRAP_FLAG 0x100
#define INT3 0xcc

extern void __worlds_trace(int line, const uint64_t *registers);
extern int __worlds_trace_stopped(void);

// worlds_code_start.asm and worlds_code_end.asm are linked on each side of main.o.
extern char __worlds_code_start[], __worlds_code_end[];
extern char __worlds_solution_returned[];
extern char __executable_start[];

static uintptr_t code_start, code_end;
// For each byte of main.asm's code, the line it starts, or 0.
static int32_t *line_at;

static struct {
   uintptr_t address;
   unsigned char byte;
} patches[256];
static int patch_count;

static int in_code(uintptr_t address)
{
   return address >= code_start && address < code_end;
}

static void set_patch(uintptr_t address)
{
   for (int i = 0; i < patch_count; i++)
      if (patches[i].address == address)
         return;
   if (patch_count == (int)(sizeof patches / sizeof patches[0]))
      return;
   patches[patch_count].address = address;
   patches[patch_count].byte = *(unsigned char *)address;
   patch_count++;
   *(unsigned char *)address = INT3;
}

static int take_patch(uintptr_t address)
{
   for (int i = 0; i < patch_count; i++) {
      if (patches[i].address == address) {
         *(unsigned char *)address = patches[i].byte;
         patches[i] = patches[--patch_count];
         return 1;
      }
   }
   return 0;
}

// The length of a rep-prefixed string instruction (such as rep movsb) at an address, or 0 for any other instruction.
static int repeated_length(uintptr_t address)
{
   const unsigned char *code = (const unsigned char *)address;
   int length = 0, repeated = 0;
   while (code[length] == 0xf2 || code[length] == 0xf3 || code[length] == 0x66 || code[length] == 0x67 ||
          (code[length] >= 0x40 && code[length] <= 0x4f)) {
      if (code[length] == 0xf2 || code[length] == 0xf3)
         repeated = 1;
      length++;
   }
   unsigned char opcode = code[length];
   if (repeated && ((opcode >= 0xa4 && opcode <= 0xa7) || (opcode >= 0xaa && opcode <= 0xaf) || (opcode >= 0x6c && opcode <= 0x6f)))
      return length + 1;
   return 0;
}

// The frame layout of worlds_trace.c: rax, rbx, rcx, rdx, rsi, rdi, rbp, rsp, r8 to r15, then the flags.
static void fill_frame(const greg_t *g, uint64_t *frame)
{
   static const int order[] = {REG_RAX, REG_RBX, REG_RCX, REG_RDX, REG_RSI, REG_RDI, REG_RBP, REG_RSP,
                               REG_R8,  REG_R9,  REG_R10, REG_R11, REG_R12, REG_R13, REG_R14, REG_R15};
   for (int i = 0; i < 16; i++)
      frame[i] = (uint64_t)g[order[i]];
   frame[16] = (uint64_t)g[REG_EFL] & ~(uint64_t)TRAP_FLAG;
}

static void on_trap(int signal, siginfo_t *info, void *context)
{
   (void)signal;
   (void)info;
   greg_t *g = ((ucontext_t *)context)->uc_mcontext.gregs;
   uintptr_t rip = (uintptr_t)g[REG_RIP];

   // A call out of main.asm has come back to the int3 written at its return address.
   if (in_code(rip - 1) && take_patch(rip - 1)) {
      rip -= 1;
      g[REG_RIP] = (greg_t)rip;
   }

   if (__worlds_trace_stopped()) {
      g[REG_EFL] &= ~TRAP_FLAG;
      return;
   }

   if (in_code(rip)) {
      int line = line_at[rip - code_start];
      unsigned char first = *(unsigned char *)rip;
      if (line) {
         uint64_t frame[17];
         fill_frame(g, frame);
         __worlds_trace(line, frame);
      }
      if (__worlds_trace_stopped()) {
         g[REG_EFL] &= ~TRAP_FLAG;
      } else if ((first == 0x0f && ((unsigned char *)rip)[1] == 0x05) || first == 0xcd) {
         // After a syscall (or int), Linux traps one instruction late, so it is stepped over like a call.
         g[REG_EFL] &= ~TRAP_FLAG;
         set_patch(rip + 2);
      } else if (repeated_length(rip)) {
         // A rep-prefixed string instruction would trap once for each repeat, so it is stepped over too.
         g[REG_EFL] &= ~TRAP_FLAG;
         set_patch(rip + repeated_length(rip));
      } else {
         g[REG_EFL] |= TRAP_FLAG;
      }
      return;
   }

   g[REG_EFL] &= ~TRAP_FLAG;
   if (rip == (uintptr_t)__worlds_solution_returned)
      return;
   // A call (or a jump) out of main.asm: step again when it returns.
   uintptr_t return_address = *(uintptr_t *)g[REG_RSP];
   if (in_code(return_address))
      set_patch(return_address);
}

// Returns 1 if the program can be stepped.
int __worlds_step_setup(void)
{
   char path[4096];
   ssize_t length = readlink("/proc/self/exe", path, sizeof path - 8);
   if (length < 0)
      return 0;
   strcpy(path + length, ".lines");
   FILE *file = fopen(path, "re");
   if (!file)
      return 0;

   code_start = (uintptr_t)__worlds_code_start;
   code_end = (uintptr_t)__worlds_code_end;
   if (code_end <= code_start) {
      fclose(file);
      return 0;
   }
   line_at = calloc(code_end - code_start, sizeof *line_at);
   if (!line_at) {
      fclose(file);
      return 0;
   }
   unsigned long address;
   int line;
   while (fscanf(file, "%lx %d", &address, &line) == 2) {
      uintptr_t at = (uintptr_t)__executable_start + address;
      if (in_code(at))
         line_at[at - code_start] = line;
   }
   fclose(file);

   long page = sysconf(_SC_PAGESIZE);
   uintptr_t first_page = code_start & ~(uintptr_t)(page - 1);
   if (mprotect((void *)first_page, code_end - first_page, PROT_READ | PROT_WRITE | PROT_EXEC) != 0)
      return 0;

   // The handler runs on its own stack, so a student's stack (and its red zone) is left alone.
   stack_t stack = {.ss_sp = malloc(1 << 16), .ss_size = 1 << 16};
   if (!stack.ss_sp || sigaltstack(&stack, NULL) != 0)
      return 0;
   struct sigaction action = {.sa_sigaction = on_trap, .sa_flags = SA_SIGINFO | SA_ONSTACK};
   sigemptyset(&action.sa_mask);
   return sigaction(SIGTRAP, &action, NULL) == 0;
}
