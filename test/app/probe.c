/* Says whether a version of iOS lets the installer have libappsync.dylib. Its file has to be named installd, as the
 * library looks at that. See probe.sh for the kinds of it.
 *   installd [app folder]          what the process has, and the verdict on the signature of the app
 *   installd insert [app folder]   the same, started with DYLD_INSERT_LIBRARIES */
#include <spawn.h>
#include <stdio.h>
#include <string.h>
#include <sys/wait.h>
#include <unistd.h>

extern int csops(int, unsigned, void *, unsigned long);
extern unsigned _dyld_image_count(void);
extern const char *_dyld_get_image_name(unsigned);
extern void *CFStringCreateWithCString(void *, const char *, unsigned);
extern void CFShow(void *);
extern int MISValidateSignatureAndCopyInfo(void *, void *, void **);

static int run(int count, char **arguments)
{
    if (count > 1 && !strcmp(arguments[1], "insert")) {
        char *environment[] = {"DYLD_INSERT_LIBRARIES=/usr/lib/libappsync.dylib", 0};
        char *again[] = {arguments[0], count > 2 ? arguments[2] : 0, 0};
        int process, status = 0;
        int error = posix_spawn(&process, arguments[0], 0, 0, again, environment);
        if (error) return printf("not started: %s\n", strerror(error));
        waitpid(process, &status, 0);
        printf("ended with %#x\n", status);
        fflush(stdout);
        return 0;
    }
    unsigned flags = 0, loaded = 0;
    csops(0, 0, &flags, sizeof(flags));
    for (unsigned i = 0; i < _dyld_image_count(); i++) loaded |= strstr(_dyld_get_image_name(i), "libappsync") != 0;
    printf("flags %#x, library %s\n", flags, loaded ? "loaded" : "missing");
    if (count > 1) {
        void *info = 0;
        int verdict = MISValidateSignatureAndCopyInfo(CFStringCreateWithCString(0, arguments[1], 0x08000100), 0, &info);
        printf("verdict %#x, %s\n", verdict, info ? "with information" : "without information");
    }
    fflush(stdout);
    return 0;
}

__attribute__((used)) void begin(int count, char **arguments) { _exit(run(count, arguments)); }
__attribute__((naked, used)) void _start(void)
{
    __asm__ volatile("ldr r0, [sp]\n\tadd r1, sp, #4\n\tbic sp, sp, #7\n\tb _begin");
}
