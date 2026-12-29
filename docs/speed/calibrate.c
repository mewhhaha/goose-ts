// Linux. One arithmetic dependency chain per logical CPU, started together.
// Only the relative times on the same host with the same binary are useful.
#define _GNU_SOURCE
#include <inttypes.h>
#include <sched.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

static int64_t nanos(clockid_t clock) {
    struct timespec t;
    if (clock_gettime(clock, &t)) _exit(125);
    return (int64_t)t.tv_sec * 1000000000 + t.tv_nsec;
}

int main(int argc, char **argv) {
    int ready[2], gate[2];
    if (argc < 2 || pipe(ready) || pipe(gate)) return 125;
    for (int i = 1; i < argc; ++i) {
        char *end;
        long cpu = strtol(argv[i], &end, 10);
        if (*end || end == argv[i] || cpu < 0 || cpu >= CPU_SETSIZE) return 125;
        pid_t pid = fork();
        if (pid < 0) return 125;
        if (pid) continue;

        cpu_set_t set;
        CPU_ZERO(&set);
        CPU_SET(cpu, &set);
        if (sched_setaffinity(0, sizeof set, &set)) _exit(125);
        close(gate[1]);
        close(ready[1]);
        char byte;
        if (read(gate[0], &byte, 1) != 0) _exit(125);
        uint64_t value = 123;
        int64_t wall = nanos(CLOCK_MONOTONIC), task = nanos(CLOCK_PROCESS_CPUTIME_ID);
        for (int j = 0; j < 320000000; ++j) {
            value = value * UINT64_C(6364136223846793005) + UINT64_C(1442695040888963407);
            __asm__ volatile("" : "+r"(value)); // Don't combine successive steps.
        }
        task = nanos(CLOCK_PROCESS_CPUTIME_ID) - task;
        wall = nanos(CLOCK_MONOTONIC) - wall;
        if (value != UINT64_C(6396952938463350907)) _exit(125);
        dprintf(1, "%ld %" PRId64 " %" PRId64 " %" PRIu64 "\n", cpu, wall, task, value);
        _exit(0);
    }

    // EOF on ready means every child has pinned itself and closed its
    // copy of the gate's write end. Release all of them with a single close.
    close(ready[1]);
    char byte;
    if (read(ready[0], &byte, 1) != 0) return 125;
    close(gate[1]);
    for (int i = 1; i < argc; ++i) {
        int status;
        if (wait(&status) < 0 || !WIFEXITED(status) || WEXITSTATUS(status)) return 125;
    }
    return 0;
}
