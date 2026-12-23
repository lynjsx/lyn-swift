// Linux only, for what Swift's Glibc doesn't have. First: what a demo from Studio's Online Explorer may do: compute, read its own folder and the system's libraries,
// and print. It gets that before its program starts, and nothing it starts can have more (seccomp and Landlock).
#ifndef LYN_JAIL_SHIM_H
#define LYN_JAIL_SHIM_H

#include <errno.h>
#include <fcntl.h>
#include <linux/audit.h>
#include <linux/filter.h>
#include <linux/seccomp.h>
#include <stddef.h>
#include <stdint.h>
#include <sys/prctl.h>
#include <sys/resource.h>
#include <sys/socket.h>
#include <sys/syscall.h>
#include <unistd.h>

#ifndef O_PATH // (glibc shows it to GNU programs only; the number is the same on both processors)
#define O_PATH 010000000
#endif

#if defined(__x86_64__)
#define LYN_JAIL_ARCH AUDIT_ARCH_X86_64
#elif defined(__aarch64__)
#define LYN_JAIL_ARCH AUDIT_ARCH_AARCH64
#endif

// Landlock's interface, which older headers don't have. The numbers are the same on every processor.
// (`files` alone is what the first version took; a newer kernel takes the shorter struct too)
struct lyn_landlock_rules { uint64_t files; };
struct lyn_landlock_path { uint64_t allowed; int32_t fd; } __attribute__((packed));
#define LYN_LANDLOCK_EXECUTE 1ull
#define LYN_LANDLOCK_READ (4ull | 8ull)
#define LYN_LANDLOCK_ALL 0x1fffull
#define LYN_LANDLOCK_REFER (1ull << 13)    // from version 2
#define LYN_LANDLOCK_TRUNCATE (1ull << 14) // 3
#define LYN_LANDLOCK_IOCTL_DEV (1ull << 15) // 5

static inline int lyn_jail_path(int rules, const char *path, uint64_t allowed) {
    int fd = open(path, O_PATH | O_CLOEXEC);
    if (fd < 0) return 0; // (not every system has each)
    struct lyn_landlock_path rule = {allowed, fd};
    int r = (int)syscall(445, rules, 1, &rule, 0);
    close(fd);
    return r;
}

// Only what is under `folder` and the system's libraries can be read, only what is there can be run, nothing written.
static inline int lyn_jail_files(const char *folder) {
    int version = (int)syscall(444, NULL, 0, 1);
    if (version < 1) return -1;
    struct lyn_landlock_rules all = {LYN_LANDLOCK_ALL};
    if (version >= 2) all.files |= LYN_LANDLOCK_REFER;
    if (version >= 3) all.files |= LYN_LANDLOCK_TRUNCATE;
    if (version >= 5) all.files |= LYN_LANDLOCK_IOCTL_DEV;
    int rules = (int)syscall(444, &all, sizeof all, 0);
    if (rules < 0) return -1;
    static const char *const libraries[] = {"/usr/lib", "/usr/lib64", "/lib", "/lib64"};
    int r = lyn_jail_path(rules, folder, LYN_LANDLOCK_READ | LYN_LANDLOCK_EXECUTE);
    for (int i = 0; i < 4 && r == 0; i++) r = lyn_jail_path(rules, libraries[i], LYN_LANDLOCK_READ | LYN_LANDLOCK_EXECUTE);
    if (r == 0) r = lyn_jail_path(rules, "/usr/share/zoneinfo", LYN_LANDLOCK_READ);
    if (r == 0) r = lyn_jail_path(rules, "/etc/ld.so.cache", 4ull);
    if (r == 0) r = lyn_jail_path(rules, "/dev/null", 4ull);
    if (r == 0) r = lyn_jail_path(rules, "/dev/urandom", 4ull);
    if (r == 0) r = (int)syscall(446, rules, 0);
    close(rules);
    return r;
}

// Adds to a filter: `call` is allowed when its argument has none of `bits` (the kernel takes its lower half only)
static inline unsigned short lyn_jail_none_of(struct sock_filter *code, unsigned short n, unsigned call, unsigned argument, unsigned bits) {
    code[n++] = (struct sock_filter)BPF_JUMP(BPF_JMP | BPF_JEQ | BPF_K, call, 0, 4);
    code[n++] = (struct sock_filter)BPF_STMT(BPF_LD | BPF_W | BPF_ABS, (unsigned)(offsetof(struct seccomp_data, args) + 8 * argument));
    code[n++] = (struct sock_filter)BPF_JUMP(BPF_JMP | BPF_JSET | BPF_K, bits, 0, 1);
    code[n++] = (struct sock_filter)BPF_STMT(BPF_RET | BPF_K, SECCOMP_RET_ERRNO | EPERM);
    code[n++] = (struct sock_filter)BPF_STMT(BPF_RET | BPF_K, SECCOMP_RET_ALLOW);
    return n;
}

// The same, when its argument is one of `known`
static inline unsigned short lyn_jail_one_of(struct sock_filter *code, unsigned short n, unsigned call, unsigned argument, const unsigned *known, unsigned some) {
    code[n++] = (struct sock_filter)BPF_JUMP(BPF_JMP | BPF_JEQ | BPF_K, call, 0, (unsigned char)(some * 2 + 2));
    code[n++] = (struct sock_filter)BPF_STMT(BPF_LD | BPF_W | BPF_ABS, (unsigned)(offsetof(struct seccomp_data, args) + 8 * argument));
    for (unsigned i = 0; i < some; i++) {
        code[n++] = (struct sock_filter)BPF_JUMP(BPF_JMP | BPF_JEQ | BPF_K, known[i], 0, 1);
        code[n++] = (struct sock_filter)BPF_STMT(BPF_RET | BPF_K, SECCOMP_RET_ALLOW);
    }
    code[n++] = (struct sock_filter)BPF_STMT(BPF_RET | BPF_K, SECCOMP_RET_ERRNO | EPERM);
    return n;
}

// The system calls that a program needs to compute and print. Any other fails: there is no network, for one.
static inline int lyn_jail_calls(void) {
#ifndef LYN_JAIL_ARCH
    errno = ENOSYS;
    return -1;
#else
    static const int allowed[] = {
        __NR_read, __NR_write, __NR_readv, __NR_writev, __NR_pread64, __NR_close, __NR_fstat, __NR_newfstatat, __NR_lseek, __NR_readlinkat,
        __NR_faccessat, __NR_getdents64, __NR_getcwd, __NR_chdir, __NR_dup, __NR_dup3, __NR_pipe2, __NR_ppoll,
        __NR_mmap, __NR_mprotect, __NR_munmap, __NR_mremap, __NR_madvise, __NR_brk, __NR_execve, __NR_exit, __NR_exit_group, __NR_futex,
        __NR_set_tid_address, __NR_set_robust_list, __NR_rt_sigaction, __NR_rt_sigprocmask, __NR_rt_sigreturn, __NR_sigaltstack,
        __NR_getpid, __NR_gettid, __NR_getppid, __NR_getuid, __NR_geteuid, __NR_getgid, __NR_getegid, __NR_uname, __NR_sysinfo, __NR_getrlimit, __NR_getrusage,
        __NR_sched_yield, __NR_sched_getaffinity, __NR_sched_getparam, __NR_sched_getscheduler, __NR_clock_gettime, __NR_clock_getres, __NR_clock_nanosleep, __NR_nanosleep, __NR_gettimeofday,
        __NR_getrandom, __NR_restart_syscall, __NR_eventfd2, __NR_epoll_create1, __NR_epoll_ctl, __NR_epoll_pwait, __NR_timerfd_create, __NR_timerfd_settime,
#ifdef __NR_arch_prctl
        __NR_arch_prctl,
#endif
#ifdef __NR_open
        __NR_stat, __NR_lstat, __NR_access, __NR_readlink, __NR_poll, __NR_epoll_wait, __NR_pipe, __NR_dup2,
#endif
#ifdef __NR_statx
        __NR_statx,
#endif
#ifdef __NR_membarrier
        __NR_membarrier,
#endif
#ifdef __NR_rseq
        __NR_rseq,
#endif
#ifdef __NR_faccessat2
        __NR_faccessat2,
#endif
    };
    enum { count = sizeof allowed / sizeof allowed[0] };
    struct sock_filter code[count * 2 + 80];
    unsigned short n = 0;
    const struct sock_filter no = BPF_STMT(BPF_RET | BPF_K, SECCOMP_RET_ERRNO | EPERM), yes = BPF_STMT(BPF_RET | BPF_K, SECCOMP_RET_ALLOW);
    code[n++] = (struct sock_filter)BPF_STMT(BPF_LD | BPF_W | BPF_ABS, offsetof(struct seccomp_data, arch));
    code[n++] = (struct sock_filter)BPF_JUMP(BPF_JMP | BPF_JEQ | BPF_K, LYN_JAIL_ARCH, 1, 0);
    code[n++] = no;
    code[n++] = (struct sock_filter)BPF_STMT(BPF_LD | BPF_W | BPF_ABS, offsetof(struct seccomp_data, nr));
    for (int i = 0; i < count; i++) {
        code[n++] = (struct sock_filter)BPF_JUMP(BPF_JMP | BPF_JEQ | BPF_K, (unsigned)allowed[i], 0, 1);
        code[n++] = yes;
    }
    // Files are opened for reading only. (The first versions of Landlock let O_TRUNC empty a file that may be read)
    enum { writes = O_WRONLY | O_RDWR | O_CREAT | O_TRUNC | O_APPEND };
    n = lyn_jail_none_of(code, n, __NR_openat, 2, writes);
#ifdef __NR_open
    n = lyn_jail_none_of(code, n, __NR_open, 1, writes);
#endif
    // Threads and processes, but no namespaces, in which it would have more rights (CLONE_NEW...). clone3 has its flags in
    // memory, where they can't be looked at: glibc uses clone where there is no clone3.
    n = lyn_jail_none_of(code, n, __NR_clone, 0, 0x7e020000);
#ifdef __NR_clone3
    code[n++] = (struct sock_filter)BPF_JUMP(BPF_JMP | BPF_JEQ | BPF_K, __NR_clone3, 0, 1);
    code[n++] = (struct sock_filter)BPF_STMT(BPF_RET | BPF_K, SECCOMP_RET_ERRNO | ENOSYS);
#endif
    // Only these of what fcntl and ioctl can do (others have signals sent to another program, or type into a terminal)
    static const unsigned descriptors[] = {F_DUPFD, F_GETFD, F_SETFD, F_GETFL, F_SETFL, 1030 /* F_DUPFD_CLOEXEC */};
    static const unsigned terminals[] = {0x5401 /* TCGETS */, 0x802C542A /* TCGETS2 */, 0x5413 /* TIOCGWINSZ */, 0x5451 /* FIOCLEX */, 0x541B /* FIONREAD */};
    n = lyn_jail_one_of(code, n, __NR_fcntl, 1, descriptors, sizeof descriptors / sizeof descriptors[0]);
    n = lyn_jail_one_of(code, n, __NR_ioctl, 1, terminals, sizeof terminals / sizeof terminals[0]);
    // Signals to itself only (a program that crashes sends one)
    code[n++] = (struct sock_filter)BPF_JUMP(BPF_JMP | BPF_JEQ | BPF_K, __NR_tgkill, 0, 3);
    code[n++] = (struct sock_filter)BPF_STMT(BPF_LD | BPF_W | BPF_ABS, offsetof(struct seccomp_data, args[0]));
    code[n++] = (struct sock_filter)BPF_JUMP(BPF_JMP | BPF_JEQ | BPF_K, (unsigned)getpid(), 0, 1);
    code[n++] = yes;
    code[n++] = no;
    struct sock_fprog program = {n, code};
    return prctl(PR_SET_SECCOMP, SECCOMP_MODE_FILTER, &program);
#endif
}

// accept4 is hidden from programs that aren't GNU's: a connection that the programs a server starts don't get
static inline int lyn_accept(int fd, struct sockaddr *address, socklen_t *length) {
    return (int)syscall(__NR_accept4, fd, address, length, SOCK_CLOEXEC);
}

static inline int lyn_jail_limit(int what, unsigned long long most) {
    struct rlimit limit = {most, most};
    return setrlimit(what, &limit);
}

// Limits this process, for good. 0, or -1 with errno: then nothing may be run.
static inline int lyn_jail(const char *folder, unsigned long long memory) {
    if (lyn_jail_limit(RLIMIT_FSIZE, 0) || lyn_jail_limit(RLIMIT_CORE, 0) || lyn_jail_limit(RLIMIT_AS, memory)) return -1;
    if (prctl(PR_SET_NO_NEW_PRIVS, 1, 0, 0, 0)) return -1;
    if (lyn_jail_files(folder)) return -1;
    return lyn_jail_calls();
}

#endif
