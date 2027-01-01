// Cost of ways to get 2 MiB pages in memory that processes share, with shmem_enabled=never.
#define _GNU_SOURCE
#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>
#define H (2l << 20)
static double now(int c) { struct timespec t; clock_gettime(c, &t); return t.tv_sec * 1e3 + t.tv_nsec / 1e6; }
static int huge(char *p) { // kB of this mapping in huge pages
    FILE *f = fopen("/proc/self/smaps", "r"); char l[400]; unsigned long a, b, k; int in = 0, sum = 0;
    while (fgets(l, sizeof l, f)) {
        if (sscanf(l, "%lx-%lx ", &a, &b) == 2 && strchr(l, '-') < strchr(l, ' ')) in = (unsigned long)p >= a && (unsigned long)p < b;
        else if (in && (sscanf(l, "ShmemPmdMapped: %lu", &k) == 1 || sscanf(l, "AnonHugePages: %lu", &k) == 1)) sum += k;
    }
    fclose(f); return sum;
}
enum { POP_ONE, POP_RUN, RAW_ONE, RAW_RUN, RUN4, SMALL_WRITE, ANON, ANON_POP };
static const char *names[] = {"populate+collapse, page by page", "populate+collapse, one run", "collapse only, page by page", "collapse only, one run",
    "collapse only, runs of 4", "small pages (POPULATE_WRITE)", "private anonymous THP, touched", "private anonymous THP, POPULATE_WRITE"};
static void work(int how, char *p, int n, int spin) {
    volatile double x = 1; 
    #define SPIN if (spin) { double e = now(CLOCK_THREAD_CPUTIME_ID) + 1; while (now(CLOCK_THREAD_CPUTIME_ID) < e) x *= 1.0000001; }
    for (int i = 0; i < n; i++) {
        char *q = p + i * H; 
        if (how == POP_ONE) { madvise(q, 1, 22); if (madvise(q, H, 25)) perror("collapse"); }
        if (how == RAW_ONE && madvise(q, H, 25)) perror("collapse");
        if (how == POP_RUN && i == 0) { for (int k = 0; k < n; k++) madvise(p + k * H, 1, 22); if (madvise(p, n * H, 25)) perror("collapse"); }
        if (how == RAW_RUN && i == 0 && madvise(p, n * H, 25)) perror("collapse");
        if (how == RUN4 && i % 4 == 0 && madvise(q, 4 * H, 25)) perror("collapse");
        if (how == SMALL_WRITE) madvise(q, H, 23);
        if (how == ANON) *q = 1;
        if (how == ANON_POP && i == 0) madvise(p, n * H, 23);
        SPIN
    }
}
int main(void) {
    int N = 32;
    for (int procs = 1; procs <= 4; procs *= 4) for (int spin = 0; spin < 2; spin++) for (int how = 0; how < 8; how++) {
        double best = 1e9, cpu = 0, sum = 0; int kb = 0, rounds = 8;
        for (int r = 0; r < rounds; r++) {
            int fd = memfd_create("mb", 0); long size = 4l * N * H; if (ftruncate(fd, size)) return 1;
            char *raw = how >= ANON ? mmap(0, size + H, 3, MAP_PRIVATE | MAP_ANONYMOUS | MAP_NORESERVE, -1, 0) : mmap(0, size + H, 0, MAP_PRIVATE | MAP_ANONYMOUS | MAP_NORESERVE, -1, 0);
            char *p = (char *)(((long)raw + H - 1) & -H);
            if (how < ANON) mmap(p, size, 3, MAP_SHARED | MAP_FIXED, fd, 0);
            madvise(p, size, MADV_HUGEPAGE);
            double *out = mmap(0, 4096, 3, MAP_SHARED | MAP_ANONYMOUS, -1, 0);
            for (int k = 0; k < procs; k++) if (!fork()) {
                double a = now(CLOCK_MONOTONIC), c = now(CLOCK_PROCESS_CPUTIME_ID); work(how, p + k * N * H, N, spin);
                out[k * 3] = now(CLOCK_MONOTONIC) - a - (spin ? N : 0); out[k * 3 + 1] = now(CLOCK_PROCESS_CPUTIME_ID) - c - (spin ? N : 0); out[k * 3 + 2] = huge(p + k * N * H); _exit(0);
            }
            while (wait(0) > 0) ;
            double w = 0, c = 0; for (int k = 0; k < procs; k++) { w += out[k * 3]; c += out[k * 3 + 1]; kb = out[k * 3 + 2]; }
            w /= procs; c /= procs; sum += w; if (w < best) best = w, cpu = c;
            munmap(raw, size + H); close(fd); munmap(out, 4096);
        }
        printf("%d process%s %-5s %-40s mean %.3f best %.3f cpu %.3f ms per page, huge %d%%\n", procs, procs > 1 ? "es" : "  ", spin ? "busy" : "idle", names[how], sum / rounds / N, best / N, cpu / N, kb * 100 / (N * 2048));
        fflush(stdout);
    }
}
