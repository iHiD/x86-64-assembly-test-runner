#ifndef INTEROP_H
#define INTEROP_H

// Sends a call and returns the reply's value, which lasts until the next call.
// The return address is the one the student's code gave the library function, and the call is sent with its line.
// The format describes the arguments as printf does, with a tab before each one.
const char *exec_interop(const char *name, void *return_address, const char *format, ...);

#endif
