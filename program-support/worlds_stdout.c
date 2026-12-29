// Linked into every program that bin/build-program.sh builds, which links with
// -Wl,--wrap=printf,--wrap=puts,--wrap=putchar,--wrap=write.
// So when the student's code runs `call printf wrt ..plt`, it calls __wrap_printf here.
// Each print to stdout is sent to the caller as @stdout_written, with its line and its text,
// on the pipe that carries the program's calls. Each event is written straight away,
// and exec_interop flushes each call, so the caller reads prints and calls in the order they happened.
// Prints to other files, and every print when there is no pipe, go where they always went.

#define _GNU_SOURCE

#include <errno.h>
#include <fcntl.h>
#include <link.h>
#include <signal.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

int __real_printf(const char *format, ...);
int __real_puts(const char *text);
int __real_putchar(int c);
ssize_t __real_write(int fd, const void *data, size_t length);

// When the program traces its lines, the tracer knows which line is running,
// and its buffered events go before the print.
extern int __worlds_current_line __attribute__((weak));
extern void __worlds_trace_flush(void) __attribute__((weak));

static int calls = -2;

static int pipe_for(int fd)
{
   if (fd != STDOUT_FILENO)
      return -1;
   if (calls == -2) {
      const char *path = getenv("INTEROP_CALLS");
      calls = path ? open(path, O_WRONLY | O_CLOEXEC) : -1;
   }
   return calls;
}

// addr2line turns the address of the student's call into its line in main.asm, as interop.c does for world calls.
// It starts on the first print and answers one address at a time.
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

// The line is 0 when it isn't known, for example for a print from C code.
static int caller_line(void *return_address)
{
   static char *answer;
   static size_t answer_size;
   int line = 0;

   if (&__worlds_current_line && __worlds_current_line > 0)
      return __worlds_current_line;
   if (!return_address)
      return 0;
   if (!to_addr2line && !no_lines)
      start_addr2line();
   if (no_lines)
      return 0;

   void (*on_pipe)(int) = signal(SIGPIPE, SIG_IGN);
   // A call instruction can be 2 to 7 bytes long, and the byte before the return address is always its last.
   fprintf(to_addr2line, "%#lx\n", (unsigned long)((uintptr_t)return_address - 1 - load_address));
   if (fflush(to_addr2line) == 0 && getline(&answer, &answer_size, from_addr2line) >= 0) {
      char *colon = strrchr(answer, ':');
      if (colon && colon - answer >= 4 && strncmp(colon - 4, ".asm", 4) == 0)
         line = atoi(colon + 1);
   } else {
      no_lines = 1;
   }
   signal(SIGPIPE, on_pipe);
   return line;
}

static void write_all(int fd, const char *data, size_t length)
{
   while (length > 0) {
      ssize_t written = __real_write(fd, data, length);
      if (written < 0 && errno == EINTR)
         continue;
      if (written <= 0)
         return;
      data += written;
      length -= (size_t)written;
   }
}

// A line of 0 is sent as an empty field.
static void send(int fd, int line, const char *text, size_t length)
{
   char start[48];
   size_t size = line > 0 ? (size_t)snprintf(start, sizeof start, "@stdout_written\t%d\t", line)
                          : (size_t)snprintf(start, sizeof start, "@stdout_written\t\t");
   // Each character becomes at most two, and the event ends with a new line.
   char *event = malloc(size + 2 * length + 1);
   if (!event)
      return;
   if (__worlds_trace_flush)
      __worlds_trace_flush();
   memcpy(event, start, size);
   for (size_t i = 0; i < length; i++) {
      char c = text[i];
      switch (c) {
      case '\t': event[size++] = '\\'; event[size++] = 't'; break;
      case '\n': event[size++] = '\\'; event[size++] = 'n'; break;
      case '\r': event[size++] = '\\'; event[size++] = 'r'; break;
      case '\\': event[size++] = '\\'; event[size++] = '\\'; break;
      default: event[size++] = c;
      }
   }
   event[size++] = '\n';
   write_all(fd, event, size);
   free(event);
}

int __wrap_printf(const char *format, ...)
{
   va_list args;
   int fd = pipe_for(STDOUT_FILENO);
   int length;

   va_start(args, format);
   if (fd < 0) {
      length = vprintf(format, args);
      va_end(args);
      return length;
   }
   char *text = NULL;
   length = vasprintf(&text, format, args);
   va_end(args);
   if (length < 0)
      return length;
   // Anything the program printed to stdout before goes first.
   fflush(stdout);
   send(fd, caller_line(__builtin_return_address(0)), text, (size_t)length);
   free(text);
   return length;
}

int __wrap_puts(const char *text)
{
   int fd = pipe_for(STDOUT_FILENO);
   if (fd < 0)
      return __real_puts(text);

   size_t length = strlen(text);
   char *line = malloc(length + 1);
   if (!line)
      return EOF;
   memcpy(line, text, length);
   line[length] = '\n';
   fflush(stdout);
   send(fd, caller_line(__builtin_return_address(0)), line, length + 1);
   free(line);
   return (int)(length + 1);
}

int __wrap_putchar(int c)
{
   int fd = pipe_for(STDOUT_FILENO);
   if (fd < 0)
      return __real_putchar(c);

   char character = (char)c;
   fflush(stdout);
   send(fd, caller_line(__builtin_return_address(0)), &character, 1);
   return (unsigned char)c;
}

ssize_t __wrap_write(int fd, const void *data, size_t length)
{
   int calls_fd = pipe_for(fd);
   if (calls_fd < 0)
      return __real_write(fd, data, length);

   fflush(stdout);
   send(calls_fd, caller_line(__builtin_return_address(0)), data, length);
   return (ssize_t)length;
}
