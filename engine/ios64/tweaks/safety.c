/* The safe mode of iOS 11: ElleKit's loader brings this into SpringBoard before the tweaks.
 *
 * When SpringBoard crashes, a file remains, and the loader leaves all tweaks out while it is there. This tells so after the
 * next start of SpringBoard, and the button takes the file away again. ElleKit's own needs Swift, which iOS has since 12.2. */
#include <CoreFoundation/CoreFoundation.h>
#include <fcntl.h>
#include <pthread.h>
#include <signal.h>
#include <stdlib.h>
#include <unistd.h>

/* iOS has this one, but the SDK keeps it to itself. */
extern SInt32 display_alert(CFTimeInterval, CFOptionFlags level, CFURLRef, CFURLRef, CFURLRef, CFStringRef title, CFStringRef text,
                            CFStringRef button, CFStringRef other, CFStringRef third, CFOptionFlags *answer)
    __asm__("_CFUserNotificationDisplayAlert");

static const char file[] = "/var/mobile/.eksafemode"; /* as the loader has it */
static const int signals[] = {SIGILL, SIGTRAP, SIGABRT, SIGBUS, SIGSEGV, SIGSYS};
enum { COUNT = sizeof(signals) / sizeof(*signals) };

static void crashed(int number)
{
    const int out = open(file, O_CREAT | O_WRONLY, 0644);
    if (out >= 0) close(out);
    /* It goes on to crash as it would have. */
    signal(number, SIG_DFL);
    raise(number);
}

static void *tell(void *unused)
{
    CFOptionFlags answer = 0;
    (void)unused;
    /* The window of SpringBoard has to be there. */
    sleep(6);
    const SInt32 result = display_alert(0, 1, 0, 0, 0, CFSTR("Safe Mode"),
        CFSTR("SpringBoard crashed, so it is running without tweaks now. In Cydia, you can remove the one that caused this."),
        CFSTR("Restart with Tweaks"), CFSTR("Stay Here"), 0, &answer);
    if (!result && !(answer & 3)) {
        unlink(file);
        _exit(0); /* launchd starts it again. */
    }
    return 0;
}

__attribute__((constructor)) static void begin(void)
{
    if (!access(file, F_OK)) {
        pthread_t thread;
        if (!pthread_create(&thread, 0, tell, 0)) pthread_detach(thread);
        return;
    }
    for (int i = 0; i < COUNT; i++) {
        struct sigaction action = {.sa_handler = crashed, .sa_flags = SA_ONSTACK | SA_RESETHAND};
        sigemptyset(&action.sa_mask);
        sigaction(signals[i], &action, 0);
    }
}
