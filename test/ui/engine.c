/*
 * Stands in for the framework of Light Touch's emulator, which only exists for real devices. It knows two of the
 * machines. What it starts only shows where it is touched, and writes down what it is sent. With UI_TEST_PAD, they have
 * the panel of an iPad, which is mounted on its side: a dark bar is at the top of what such a guest shows.
 */
#include <CoreFoundation/CoreFoundation.h>
#include <copyfile.h>
#include <limits.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#include "LightTouchEngine.h"

enum { WIDTH = 320, HEIGHT = 480, PAD_WIDTH = 1024, PAD_HEIGHT = 768, BAR = 40, SPOT = 14, FRAMES = 4 };

static bool is_pad(void) { return getenv("UI_TEST_PAD") != NULL; }

const lighttouch_machine *qemu_ios_device_info_at(int index) {
    static lighttouch_machine machines[] = {
        {.machine = "iPhone-2G", .board = "m68ap", .screen_width = 320, .screen_height = 480, .screen_scale = 1,
         .has_cellular = true, .panel_min = 64, .panel_max_width = 1024, .panel_max_height = 511, .panel_width_step = 2},
        {.machine = "iPhone-3G", .board = "n82ap", .screen_width = 320, .screen_height = 480, .screen_scale = 1,
         .has_cellular = true, .panel_min = 64, .panel_max_width = 1024, .panel_max_height = 511, .panel_width_step = 2},
        {.machine = "iPod-Touch-1G", .board = "n45ap", .screen_width = 320, .screen_height = 480, .screen_scale = 1,
         .panel_min = 64, .panel_max_width = 1024, .panel_max_height = 511, .panel_width_step = 2},
    };
    for (size_t i = 0; is_pad() && i < sizeof(machines) / sizeof(machines[0]); i++) {
        machines[i].screen_width = PAD_WIDTH;
        machines[i].screen_height = PAD_HEIGHT;
    }
    return index >= 0 && index < (int)(sizeof(machines) / sizeof(machines[0])) ? &machines[index] : NULL;
}

/* tour.sh made one. */
bool guest_tls_prepare(const char *path) {
    char source[PATH_MAX];
    CFURLRef url = CFBundleCopyResourceURL(CFBundleGetMainBundle(), CFSTR("authority"), CFSTR("key"), NULL);
    if (!url) {
        return false;
    }
    bool found = CFURLGetFileSystemRepresentation(url, true, (UInt8 *)source, sizeof(source));
    CFRelease(url);
    return found && copyfile(source, path, NULL, COPYFILE_DATA) == 0;
}

static atomic_bool runs, stops;
static atomic_int touch_x = -1, touch_y = -1, held = 1;
static atomic_ullong picture = 1;

int qemu_ios_main(int argc, char **argv) {
    atomic_store(&stops, false);
    atomic_store(&runs, true);
    puts("ENGINE started");
    while (!atomic_load(&stops)) {
        usleep(20000);
        atomic_fetch_add(&picture, 1);
    }
    atomic_store(&runs, false);
    puts("ENGINE stopped");
    return 0;
}

void qemu_ios_ui_attach(void (*callback)(void *), void *context) {}
bool qemu_ios_ui_ready(void) { return atomic_load(&runs); }

/* Squares with a line that moves, and a spot at the last touch */
bool qemu_ios_ui_frame(const void **pixels, int *width, int *height, uint64_t *serial) {
    static uint32_t frames[FRAMES][PAD_WIDTH * PAD_HEIGHT];
    const int w = is_pad() ? PAD_WIDTH : WIDTH, h = is_pad() ? PAD_HEIGHT : HEIGHT;
    uint64_t number = atomic_load(&picture);
    if (!atomic_load(&runs) || number == *serial) {
        return false;
    }
    uint32_t *frame = frames[number % FRAMES];
    const int side = atomic_load(&held);
    int left = atomic_load(&touch_x), top = atomic_load(&touch_y);
    for (int y = 0; y < h; y++) {
        for (int x = 0; x < w; x++) {
            bool is_spot = left >= 0 && abs(x - left) < SPOT && abs(y - top) < SPOT;
            bool is_line = y == (int)(number * 2 % h);
            int from_top = !is_pad() ? BAR : side == 1 ? x : side == 2 ? w - 1 - x : side == 3 ? y : h - 1 - y;
            frame[y * w + x] = is_spot ? 0xffff3b30 : from_top < BAR ? 0xff101010 : is_line ? 0xffffffff : (x / 40 + y / 40) % 2 ? 0xff27527c : 0xff3a75ad;
        }
    }
    *pixels = frame;
    *width = w;
    *height = h;
    *serial = number;
    return true;
}

void qemu_ios_ui_touch(int slot, int phase, double x, double y) {
    printf("ENGINE touch %d %.2f %.2f\n", phase, x, y);
    atomic_store(&touch_x, (int)(x * (is_pad() ? PAD_WIDTH : WIDTH)));
    atomic_store(&touch_y, (int)(y * (is_pad() ? PAD_HEIGHT : HEIGHT)));
}

void qemu_ios_ui_touch2(int phase, double x, double y) {}
void qemu_ios_ui_button(int button, bool down) { printf("ENGINE button %d %s\n", button, down ? "down" : "up"); }
void qemu_ios_ui_power(bool plugged_in, int level) { printf("ENGINE power %s %d\n", plugged_in ? "in" : "out", level); }
bool qemu_ios_ui_orientation(int value) {
    printf("ENGINE held %d\n", value);
    atomic_store(&held, value);
    return true;
}
void qemu_ios_ui_pause(void) { puts("ENGINE paused"); }
void qemu_ios_ui_resume(void) { puts("ENGINE resumed"); }
void qemu_ios_ui_quit(void) { atomic_store(&stops, true); }
void qemu_ios_ui_powerdown(void) {}
char *qemu_ios_agent_report(uint64_t *serial) { return NULL; }
int qemu_ios_agent_status(void) { return 0; }
bool qemu_ios_agent_request(const char *request) { return false; }
char *qemu_ios_agent_result(void) { return NULL; }
void qemu_ios_agent_free_result(char *result) {}
void qemu_ios_agent_cancel(const char *id) {}
uint64_t qemu_ios_audio_capture_start(void) { return 0; }
int qemu_ios_audio_capture_read(uint64_t generation, void *buffer, int capacity, double *seconds) { return 0; }
int qemu_ios_camera_wanted(void) { return 0; }
void qemu_ios_camera_frame(int camera, const void *luma, size_t luma_stride,
                           const void *chroma, size_t chroma_stride, int width, int height) {}
void qemu_ios_set_page_opener(bool (*opener)(int socket)) {}
void qemu_ios_use_code_memory(void *executable, void *writable, size_t size) {}
