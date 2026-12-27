/*
 * Stands in for the framework of Light Touch's emulator, which only exists for real devices. It knows two of the
 * machines, and starts none.
 */
#include <CoreFoundation/CoreFoundation.h>
#include <copyfile.h>
#include <limits.h>

#include "LightTouchEngine.h"

const lighttouch_machine *qemu_ios_device_info_at(int index) {
    static const lighttouch_machine machines[] = {
        {.machine = "iPhone-2G", .board = "m68ap", .screen_width = 320, .screen_height = 480, .screen_scale = 1,
         .has_cellular = true, .panel_min = 64, .panel_max_width = 1024, .panel_max_height = 511, .panel_width_step = 2},
        {.machine = "iPod-Touch-1G", .board = "n45ap", .screen_width = 320, .screen_height = 480, .screen_scale = 1,
         .panel_min = 64, .panel_max_width = 1024, .panel_max_height = 511, .panel_width_step = 2},
    };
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

int qemu_ios_main(int argc, char **argv) { return 1; }
void qemu_ios_ui_attach(void (*callback)(void *), void *context) {}
bool qemu_ios_ui_ready(void) { return false; }
bool qemu_ios_ui_frame(const void **pixels, int *width, int *height, uint64_t *serial) { return false; }
void qemu_ios_ui_touch(int slot, int phase, double x, double y) {}
void qemu_ios_ui_touch2(int phase, double x, double y) {}
void qemu_ios_ui_button(int button, bool down) {}
void qemu_ios_ui_pause(void) {}
void qemu_ios_ui_resume(void) {}
void qemu_ios_ui_quit(void) {}
void qemu_ios_ui_powerdown(void) {}
char *qemu_ios_agent_report(uint64_t *serial) { return NULL; }
uint64_t qemu_ios_audio_capture_start(void) { return 0; }
int qemu_ios_audio_capture_read(uint64_t generation, void *buffer, int capacity, double *seconds) { return 0; }
int qemu_ios_camera_wanted(void) { return 0; }
void qemu_ios_camera_frame(int camera, const void *luma, size_t luma_stride,
                           const void *chroma, size_t chroma_stride, int width, int height) {}
void qemu_ios_set_page_opener(bool (*opener)(int socket)) {}
void qemu_ios_use_code_memory(void *executable, void *writable, size_t size) {}
