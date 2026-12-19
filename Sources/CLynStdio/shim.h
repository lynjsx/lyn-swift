// Linux only. There stdout and stderr are variables of C, which Swift 6 doesn't let a program use.
#ifndef LYN_STDIO_SHIM_H
#define LYN_STDIO_SHIM_H

#include <stdio.h>

static inline void lyn_stderr(const char *text) { fputs(text, stderr); }
static inline void lyn_stdout_by_line(void) { setvbuf(stdout, NULL, _IOLBF, 0); }

#endif
