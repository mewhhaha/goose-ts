// Sample only the program launched here and its forks. Linux x86-64.
// Columns are pid, elapsed ns, on-CPU ns since the previous stop, PC,
// interrupted syscall (-1 in userspace) and madvise advice (-1 otherwise).
// PC zero accounts for the time before the initial stop and after the last sample.
// In --resident mode read smaps_rollup without interrupting the running workers.
// Columns are sweep start (ns), pid, RSS, PSS, anonymous/file/shared-memory PSS
// (all KiB), elapsed time within the sweep (ns). Missing values are -1.
// Never use a traced run as a timing. A stop can interrupt a system call.
#define _GNU_SOURCE
#include <errno.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ptrace.h>
#include <sys/syscall.h>
#include <sys/user.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

static void fail(const char *what) {
    perror(what);
    exit(125);
}

static long long nanos(clockid_t id) {
    struct timespec t;
    if (clock_gettime(id, &t)) fail("clock_gettime");
    return (long long)t.tv_sec * 1000000000 + t.tv_nsec;
}

struct process {
    pid_t pid;
    long long previous;
    int pending;
};
static struct process workers[128];
static size_t count;

static struct process *find(pid_t pid) {
    for (size_t i = 0; i < count; ++i)
        if (workers[i].pid == pid) return workers + i;
    if (count == sizeof workers / sizeof *workers) {
        fprintf(stderr, "Too many forks\n");
        exit(125);
    }
    workers[count] = (struct process){.pid = pid};
    return workers + count++;
}

static void resident(FILE *log, long long start) {
    long long offset = nanos(CLOCK_MONOTONIC) - start;
    for (size_t i = 0; i < count; ++i) {
        pid_t pid = workers[i].pid;
        char path[80], line[256];
        snprintf(path, sizeof path, "/proc/%d/smaps_rollup", pid);
        FILE *map = fopen(path, "r");
        long rss = -1, pss = -1, anon = -1, file = -1, shared = -1;
        if (map) {
            while (fgets(line, sizeof line, map)) {
                if (sscanf(line, "Rss: %ld", &rss) == 1) continue;
                if (sscanf(line, "Pss: %ld", &pss) == 1) continue;
                if (sscanf(line, "Pss_Anon: %ld", &anon) == 1) continue;
                if (sscanf(line, "Pss_File: %ld", &file) == 1) continue;
                if (sscanf(line, "Pss_Shmem: %ld", &shared) == 1) continue;
            }
            if (ferror(map) && errno != ESRCH && errno != ENOENT) fail(path);
            fclose(map);
        } else if (errno != ESRCH && errno != ENOENT) fail(path);
        fprintf(log, "%lld %d %ld %ld %ld %ld %ld %lld\n", offset, pid, rss, pss, anon, file, shared,
                nanos(CLOCK_MONOTONIC) - start - offset);
    }
}

int main(int argc, char **argv) {
    int memory = argc > 1 && !strcmp(argv[1], "--resident");
    if (memory) { ++argv; --argc; }
    if (argc < 4) {
        fprintf(stderr, "usage: sample [--resident] FILE INTERVAL_US PROGRAM [ARGS...]\n");
        return 125;
    }
    char *end;
    long interval = strtol(argv[2], &end, 10);
    if (*end || interval < 100 || interval > 100000) {
        fprintf(stderr, "interval must be 100 to 100000 microseconds\n");
        return 125;
    }
    interval *= 1000;
    FILE *log = fopen(argv[1], "wxe");
    if (!log) fail(argv[1]);
    sigset_t events;
    sigemptyset(&events);
    sigaddset(&events, SIGCHLD);
    int gate[2];
    if (pipe(gate)) fail("pipe");
    pid_t main_pid = fork();
    if (main_pid < 0) fail("fork");
    if (main_pid == 0) {
        close(gate[1]);
        char byte;
        if (read(gate[0], &byte, 1) != 1) _exit(125);
        close(gate[0]);
        execvp(argv[3], &argv[3]);
        fail(argv[3]);
    }
    close(gate[0]);
    if (sigprocmask(SIG_BLOCK, &events, NULL)) fail("sigprocmask");
    if (ptrace(PTRACE_SEIZE, main_pid, 0, PTRACE_O_TRACEFORK | PTRACE_O_TRACEEXIT | PTRACE_O_EXITKILL))
        fail("PTRACE_SEIZE");
    find(main_pid);
    if (write(gate[1], "x", 1) != 1) fail("gate");
    close(gate[1]);
    long long start = nanos(CLOCK_MONOTONIC), next = start;
    srandom((unsigned)start);
    int code = 125;
    for (;;) {
        int status;
        pid_t pid = waitpid(-1, &status, __WALL | WNOHANG);
        if (pid == -1) {
            if (errno == ECHILD) break;
            if (errno == EINTR) continue;
            fail("waitpid");
        }
        long long now = nanos(CLOCK_MONOTONIC);
        if (!pid) {
            if (now < next) {
                struct timespec timeout = {.tv_nsec = next - now};
                if (sigtimedwait(&events, NULL, &timeout) < 0 && errno != EAGAIN && errno != EINTR)
                    fail("sigtimedwait");
            } else {
                // Jitter avoids sampling a fixed point in a periodic loop.
                next = now + interval / 2 + random() % interval;
                if (memory) {
                    resident(log, start);
                    continue;
                }
                for (size_t i = 0; i < count; ++i) {
                    struct process *p = workers + i;
                    // A concurrent fork stop may have consumed the last interrupt.
                    if (ptrace(PTRACE_INTERRUPT, p->pid, 0, 0) == 0) p->pending = 1;
                    else if (errno != ESRCH && errno != EIO) fail("PTRACE_INTERRUPT");
                }
            }
            continue;
        }
        struct process *p = find(pid);
        if (WIFEXITED(status) || WIFSIGNALED(status)) {
            if (pid == main_pid)
                code = WIFEXITED(status) ? WEXITSTATUS(status) : 128 + WTERMSIG(status);
            *p = workers[--count];
            continue;
        }
        int event = status >> 16;
        if (!memory && (event == PTRACE_EVENT_STOP || event == PTRACE_EVENT_EXIT)) {
            clockid_t clock;
            int err = clock_getcpuclockid(pid, &clock);
            if (err) { errno = err; fail("clock_getcpuclockid"); }
            long long cpu = nanos(clock);
            unsigned long long pc = 0;
            long long syscall_nr = -1, advice = -1;
            if (event == PTRACE_EVENT_STOP && p->pending) {
                struct user_regs_struct regs;
                if (ptrace(PTRACE_GETREGS, pid, 0, &regs)) fail("PTRACE_GETREGS");
                pc = regs.rip;
                syscall_nr = (long long)regs.orig_rax;
                if (syscall_nr == SYS_madvise) advice = (long long)regs.rdx;
                p->pending = 0;
            }
            fprintf(log, "%d %lld %lld %llx %lld %lld\n", pid, now-start, cpu-p->previous, pc, syscall_nr, advice);
            p->previous = cpu;
        }
        // Each new child reports its own initial stop, possibly before the parent's fork stop.
        if (ptrace(PTRACE_CONT, pid, 0, event ? 0 : WSTOPSIG(status)) && errno != ESRCH) fail("PTRACE_CONT");
    }
    if (fclose(log)) fail("fclose");
    return code;
}
