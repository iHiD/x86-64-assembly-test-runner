#define _GNU_SOURCE

#include "interop.h"

#include <fcntl.h>
#include <link.h>
#include <signal.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

extern void solution(void);

static FILE *calls;
static FILE *replies;
static char *reply;
static size_t reply_size;

// addr2line turns an address in the program into a line of the student's file.
// It starts on the first call and answers one address at a time.
static FILE *to_addr2line;
static FILE *from_addr2line;
static uintptr_t load_address;
static int no_lines;

static int first_object(struct dl_phdr_info *info, size_t size, void *data)
{
   (void)size;
   *(uintptr_t *)data = info->dlpi_addr;
   return 1;
}

static void start_addr2line(void)
{
   char program[4096];
   int in[2], out[2];
   ssize_t length = readlink("/proc/self/exe", program, sizeof program - 1);

   no_lines = 1;
   if (length < 0 || pipe2(in, O_CLOEXEC) < 0 || pipe2(out, O_CLOEXEC) < 0)
      return;
   program[length] = '\0';

   pid_t child = fork();
   if (child < 0)
      return;
   if (child == 0) {
      int null = open("/dev/null", O_WRONLY);
      dup2(in[0], STDIN_FILENO);
      dup2(out[1], STDOUT_FILENO);
      dup2(null, STDERR_FILENO);
      execlp("addr2line", "addr2line", "-e", program, (char *)NULL);
      _exit(127);
   }
   close(in[0]);
   close(out[1]);
   to_addr2line = fdopen(in[1], "w");
   from_addr2line = fdopen(out[0], "r");
   dl_iterate_phdr(first_object, &load_address);
   no_lines = 0;
}

// The line is 0 if the program has no debug information or the machine has no addr2line.
static int caller_line(void *return_address)
{
   static char *answer;
   static size_t answer_size;
   int line = 0;

   if (!return_address)
      return 0;
   if (!to_addr2line && !no_lines)
      start_addr2line();
   if (no_lines)
      return 0;

   // If addr2line didn't start, writing to it must not end the program.
   void (*on_pipe)(int) = signal(SIGPIPE, SIG_IGN);
   // A call instruction can be 2 to 7 bytes long, and the byte before the return address is always its last.
   fprintf(to_addr2line, "%#lx\n", (unsigned long)((uintptr_t)return_address - 1 - load_address));
   if (fflush(to_addr2line) == 0 && getline(&answer, &answer_size, from_addr2line) >= 0) {
      // A call from C code, such as main below, has no line in the student's assembly.
      char *colon = strrchr(answer, ':');
      if (colon && colon - answer >= 4 && strncmp(colon - 4, ".asm", 4) == 0)
         line = atoi(colon + 1);
   } else {
      no_lines = 1;
   }
   signal(SIGPIPE, on_pipe);
   return line;
}

// A student's atexit handler can't keep the program alive after _exit.
static void stop(int code)
{
   fflush(NULL);
   _exit(code);
}

const char *exec_interop(const char *name, void *return_address, const char *format, ...)
{
   va_list args;

   fprintf(calls, "%s\t%d", name, caller_line(return_address));
   va_start(args, format);
   vfprintf(calls, format, args);
   va_end(args);
   fputc('\n', calls);
   fflush(calls);

   if (getline(&reply, &reply_size, replies) < 0)
      stop(1);
   reply[strcspn(reply, "\n")] = '\0';

   char *value = strchr(reply, '\t');
   if (value)
      *value++ = '\0';
   if (strcmp(reply, "done") == 0)
      stop(0);
   if (strcmp(reply, "ok") != 0)
      stop(1);
   return value ? value : "";
}

// The pipes close when another program starts, so addr2line doesn't hold them open.
__attribute__((constructor)) static void start_interop(void)
{
   const char *calls_path = getenv("INTEROP_CALLS");
   const char *replies_path = getenv("INTEROP_REPLIES");

   if (!calls_path || !replies_path || !(calls = fopen(calls_path, "we")) ||
       !(replies = fopen(replies_path, "re"))) {
      fputs("INTEROP_CALLS and INTEROP_REPLIES must name the two pipes.\n", stderr);
      _exit(1);
   }
   exec_interop("program_started", NULL, "");
}

// The student writes solution, as they write a function for a C test file to call in an exercise.
// Its result is ignored, so whatever it leaves in eax can't become the program's exit code.
int main(void)
{
   solution();
   return 0;
}
