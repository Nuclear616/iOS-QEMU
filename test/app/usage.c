/* Says which programs of the guest use the processor: usage [seconds]. usage kill <name> ends one,
 * and usage watch <name> <seconds> tells what one does while it starts. Built by probe.sh. */
#include <signal.h>
#include <mach/mach_time.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

extern int proc_listallpids(void *, int);
extern int proc_name(int, void *, unsigned);
extern int proc_pidinfo(int, int, unsigned long long, void *, int);

struct task { unsigned long long size, resident, user, system, threads_user, threads_system; int more[12]; };
struct entry { int pid; unsigned long long before, after; };

static unsigned long long used(int pid)
{
    struct task task;
    return proc_pidinfo(pid, 4, 0, &task, sizeof(task)) == sizeof(task) ? task.user + task.system : 0;
}

static int by_use(const void *a, const void *b)
{
    const struct entry *x = a, *y = b;
    unsigned long long p = x->after - x->before, q = y->after - y->before;
    return p < q ? 1 : p > q ? -1 : 0;
}

static struct entry entries[1024];

static void run(int seconds)
{
    static int pids[1024];
    int count = proc_listallpids(pids, sizeof(pids)), kept = 0;
    if (count > 1024) count = 1024;
    unsigned long long start = mach_absolute_time();
    for (int i = 0; i < count; i++) entries[i].before = used(entries[i].pid = pids[i]);
    if (seconds) sleep(seconds);
    unsigned long long time = mach_absolute_time() - start;
    for (int i = 0; i < count; i++) {
        entries[i].after = used(entries[i].pid);
        if (!seconds) entries[i].before = 0;
        if (entries[i].after > entries[i].before) entries[kept++] = entries[i];
    }
    qsort(entries, kept, sizeof(*entries), by_use);
    printf("%d programs, %llu ticks\n", count, time);
    for (int i = 0; i < kept && i < 40; i++) {
        char name[64] = "";
        unsigned long long use = entries[i].after - entries[i].before;
        proc_name(entries[i].pid, name, sizeof(name));
        if (seconds) printf("%5u.%u%% ", (unsigned)(use * 100 / time), (unsigned)(use * 1000 / time % 10));
        else printf("%8u ms ", (unsigned)(use / 24000));
        printf("%5d %s\n", entries[i].pid, name);
    }
    fflush(stdout);
}

static void end(const char *name)
{
    static int pids[1024];
    int count = proc_listallpids(pids, sizeof(pids));
    for (int i = 0; i < count && i < 1024; i++) {
        char other[64] = "";
        proc_name(pids[i], other, sizeof(other));
        if (!strcmp(name, other)) printf("%d: %d\n", pids[i], kill(pids[i], SIGKILL));
    }
    fflush(stdout);
}

/* Every 40 ms: the processor's time in ms, the page faults, those that read the disk, the calls of Mach and Unix, the
 * switches, and the threads, all of them and those that run. */
static void watch(const char *name, int seconds)
{
    static int pids[1024], old[1024];
    int known = proc_listallpids(old, sizeof(old)), pid = 0, last = -1;
    unsigned long long start = mach_absolute_time(), now;
    while ((now = mach_absolute_time() - start) < seconds * 24000000ull) {
        if (!pid) {
            int count = proc_listallpids(pids, sizeof(pids));
            for (int i = 0; i < count && !pid; i++) {
                char other[64] = "";
                int is_old = 0;
                for (int j = 0; j < known; j++) is_old |= old[j] == pids[i];
                if (is_old) continue;
                proc_name(pids[i], other, sizeof(other));
                if (!strcmp(other, name)) pid = pids[i];
            }
        }
        struct task task;
        if (pid && proc_pidinfo(pid, 4, 0, &task, sizeof(task)) == sizeof(task)) {
            int ms = (task.user + task.system) / 24000, *m = task.more;
            printf("%5u: %5d ms%s, faults %d, from disk %d, mach %d, unix %d, switches %d, threads %d/%d\n",
                   (unsigned)(now / 24000), ms, ms == last ? " =" : "", m[1], m[2], m[6], m[7], m[8], m[10], m[9]);
            last = ms;
        }
        usleep(40000);
    }
    fflush(stdout);
}

__attribute__((used)) void begin(int count, char **arguments)
{
    if (count > 3) watch(arguments[2], atoi(arguments[3]));
    else if (count > 2) end(arguments[2]);
    else run(count > 1 ? atoi(arguments[1]) : 0);
    _exit(0);
}
__attribute__((naked, used)) void _start(void)
{
    __asm__ volatile("ldr r0, [sp]\n\tadd r1, sp, #4\n\tbic sp, sp, #7\n\tb _begin");
}
