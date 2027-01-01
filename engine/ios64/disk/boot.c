// The kernel, the device tree and the boot arguments as they lie in memory when the kernel starts. This is what Apple's
// boot loader does on a device; the formats are those of asoft-ios's tools (mkpayload.py, qemu-sweet.py, adt.py; MIT).
#include "internal.h"
#include "ios64disk.h"

#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>

enum { LINE = 608, SEGMENTS = 0x48 + LINE, PAGE = 0x4000 };
static const uint64_t FRAMES = 0x44000000, START = 0x40200000;

static void set32(uint8_t *p, uint32_t v) { for (int i = 0; i < 4; i++) p[i] = (uint8_t)(v >> 8 * i); }
static void set64(uint8_t *p, uint64_t v) { set32(p, (uint32_t)v); set32(p + 4, (uint32_t)(v >> 32)); }

// One property: 32 characters of its name, the size of its value, the value. 0 at the end or when it is damaged.
static size_t property(const uint8_t *b, size_t size, size_t at) {
    if (size < 36 || at > size - 36) return 0;
    uint64_t n = le32(b + at + 32) & 0x7fffffff;
    uint64_t next = at + 36 + ((n + 3) & ~3ull);
    return next <= size ? (size_t)next : 0;
}
static bool named(const uint8_t *p, const char *name) { return !strncmp((const char *)p, name, 32); }

// Finds a node by its name, looking through the whole tree. `*end` is where its properties end.
static size_t find_node(const uint8_t *b, size_t size, size_t at, const char *name, int depth, size_t *next, size_t *end, size_t *found) {
    if (depth > 16 || size < 8 || at > size - 8) return 0;
    uint32_t properties = le32(b + at), kids = le32(b + at + 4);
    size_t p = at + 8;
    bool here = false;
    for (uint32_t i = 0; i < properties; i++) {
        size_t q = property(b, size, p);
        if (!q) return 0;
        uint32_t n = le32(b + p + 32) & 0x7fffffff;
        if (named(b + p, "name") && n == strlen(name) + 1 && !memcmp(b + p + 36, name, n)) here = true;
        p = q;
    }
    if (here && !*found) { *found = at; *end = p; }
    for (uint32_t i = 0; i < kids; i++) if (!find_node(b, size, p, name, depth + 1, &p, end, found)) return 0;
    *next = p;
    return 1;
}

static uint8_t *value(uint8_t *b, size_t size, size_t node, const char *name, uint32_t wanted) {
    size_t p = node + 8;
    for (uint32_t i = 0; i < le32(b + node); i++) {
        if (named(b + p, name)) return (le32(b + p + 32) & 0x7fffffff) == wanted ? b + p + 36 : NULL;
        if (!(p = property(b, size, p))) return NULL;
    }
    return NULL;
}

// The contents of an IM4P file: the fourth element of an ASN.1 sequence, often compressed
static uint8_t *im4p(const uint8_t *b, size_t size, size_t *out_size) {
    size_t at = 0, n = 0;
    for (int i = 0; i < 5; i++) { // the sequence, "IM4P", the kind, a description, the contents
        static const uint8_t KIND[] = { 0x30, 0x16, 0x16, 0x16, 0x04 };
        if (at + 2 > size || b[at] != KIND[i]) return NULL;
        n = b[at + 1]; at += 2;
        if (n & 0x80) {
            size_t k = n & 0x7f;
            if (k > 4 || k > size - at) return NULL;
            for (n = 0; k--; ) n = n << 8 | b[at++];
        }
        if (n > size - at) return NULL;
        if (i && i < 4) at += n;
    }
    uint8_t *o;
    if (n > 4 && !memcmp(b + at, "bvx", 3)) {
        size_t room = 4 << 20;
        if (!(o = malloc(room))) return NULL;
        *out_size = i64_unpack_lzfse(o, room, b + at, n);
        if (!*out_size || *out_size == room) { free(o); return NULL; }
        return o;
    }
    if ((o = malloc(n + 1))) { memcpy(o, b + at, n); *out_size = n; }
    return o;
}

static bool save(const char *path, const uint8_t *b, size_t size) {
    int fd = open(path, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0644);
    bool ok = fd >= 0;
    for (size_t at = 0; ok && at < size;) {
        ssize_t n = write(fd, b + at, size - at < 1 << 26 ? size - at : 1 << 26);
        ok = n > 0; at += ok ? (size_t)n : 0;
    }
    if (fd >= 0 && close(fd)) ok = false;
    return ok;
}

// Whether the node whose number of properties is at `node` has one with the same name
static bool has(const uint8_t *tree, size_t size, size_t node, const uint8_t *name) {
    size_t p = node + 8;
    for (uint32_t i = le32(tree + node); i-- && p; p = property(tree, size, p)) if (!memcmp(tree + p, name, 32)) return true;
    return false;
}

// The app's tree with the product's properties from Apple's
static uint8_t *join(const uint8_t *tree, size_t size, const uint8_t *apple, size_t apple_size, size_t *out_size) {
    size_t next, from = 0, from_end = 0, to = 0, to_end = 0;
    if (!find_node(apple, apple_size, 0, "product", 0, &next, &from_end, &from) || !from) return NULL;
    if (!find_node(tree, size, 0, "product", 0, &next, &to_end, &to) || !to) return NULL;
    uint8_t *o = malloc(size + (from_end - from) + 64);
    if (!o) return NULL;
    memcpy(o, tree, to_end);
    size_t n = to_end;
    uint32_t count = le32(tree + to);
    for (size_t p = from + 8, q; p < from_end; p = q) {
        q = property(apple, apple_size, p);
        if (!q) { free(o); return NULL; }
        if (le32(apple + p + 32) >> 31 || named(apple + p, "name") || named(apple + p, "AAPL,phandle")) continue; // filled in by the boot loader
        if (has(tree, size, to, apple + p)) continue; // iOS 16 comes from another iPhone than the one that it runs on
        memcpy(o + n, apple + p, q - p);
        if (named(apple + p, "artwork-display-gamut")) { // the emulated display has plain sRGB
            static const char SRGB[8] = "sRGB";
            set32(o + n + 32, 5); memcpy(o + n + 36, SRGB, 8); n += 44;
        } else n += q - p;
        count++;
    }
    set32(o + to, count);
    memcpy(o + n, tree + to_end, size - to_end);
    *out_size = n + size - to_end;
    return o;
}

// Adds a property at the start of the node whose number of properties is at `node`. free() the result.
static uint8_t *add_property(const uint8_t *tree, size_t size, size_t node, const char *name, const void *data, size_t length, size_t *out_size) {
    size_t room = 36 + ((length + 3) & ~(size_t)3), at = node + 8;
    uint8_t *o = strlen(name) < 32 && length < 1 << 24 && at <= size ? calloc(1, size + room) : NULL;
    if (!o) return NULL;
    memcpy(o, tree, at);
    set32(o + node, le32(tree + node) + 1);
    memcpy(o + at, name, strlen(name)); set32(o + at + 32, (uint32_t)length); memcpy(o + at + 36, data, length);
    memcpy(o + at + room, tree + at, size - at);
    *out_size = size + room;
    return o;
}

bool i64_boot_files(const void *kernel, size_t kernel_size, const void *tree_, size_t tree_size, const void *apple_, size_t apple_size,
                    const char *line, const void *files, size_t files_size, uint64_t memory, const char *image, const char *start, uint64_t *address, uint64_t *entry, char *error, size_t error_size) {
    const uint8_t *k = kernel;
    const char *why = "the kernel's file is damaged";
    uint8_t *apple = NULL, *tree = NULL, *b = NULL;
    size_t apple_length = 0, length = 0, next, end, chosen = 0;
    bool ok = false;
    if (kernel_size < SEGMENTS || memcmp(k, "SWEETXNU", 8) || le32(k + 8) != 1) goto end;
    uint32_t segments = le32(k + 12);
    uint64_t base = le64(k + 16), at = le64(k + 24), top = le64(k + 48), physical = le64(k + 56);
    if (segments > 64 || SEGMENTS + 32ull * segments > kernel_size || top < base || top - base > 1 << 29 || physical % PAGE) goto end;
    if (strlen(line) >= LINE) { why = "the boot arguments are too long"; goto end; }
    why = "the firmware's device tree can't be read";
    if (!(apple = im4p(apple_, apple_size, &apple_length)) || !(tree = join(tree_, tree_size, apple, apple_length, &length))) goto end;
    why = "the app's device tree is damaged";
    if (!find_node(tree, length, 0, "chosen", 0, &next, &end, &chosen) || !chosen) goto end;
    uint8_t *seed = value(tree, length, chosen, "random-seed", 64), *dram = value(tree, length, chosen, "dram-size", 8), *place = value(tree, length, chosen, "dram-base", 8);
    if (!seed || !dram || !place || le64(place) != physical) goto end;
    set64(dram, memory);
    size_t display = 0;
    if (!find_node(tree, length, 0, "disp0", 0, &next, &end, &display) || !display) goto end;
    const uint8_t *across = value(tree, length, display, "canvas-width", 4), *down = value(tree, length, display, "canvas-height", 4);
    if (!across || !down) goto end;
    uint32_t width = le32(across), height = le32(down);
    if (files_size) {
        uint8_t *more = add_property(tree, length, chosen, "start-files", files, files_size, &length);
        if (!more) { why = "out of memory"; goto end; }
        free(tree); tree = more;
        seed = value(tree, length, chosen, "random-seed", 64); // it has moved
        if (!seed) goto end;
    }
    int fd = open("/dev/urandom", O_RDONLY | O_CLOEXEC);
    if (fd >= 0) { if (read(fd, seed, 64) != 64) seed[0] ^= 1; close(fd); }
    why = "the kernel's file is damaged";
    uint64_t tree_at = top - base, arguments = (tree_at + length + PAGE - 1) & ~(uint64_t)(PAGE - 1), size = arguments + PAGE;
    if (!(b = calloc(1, (size_t)size))) { why = "out of memory"; goto end; }
    for (uint32_t i = 0; i < segments; i++) {
        const uint8_t *s = k + SEGMENTS + 32 * i;
        uint64_t v = le64(s), from = le64(s + 16), n = le64(s + 24);
        if (v < base || v > top || n > top - v || from > kernel_size || n > kernel_size - from) goto end;
        memcpy(b + (v - base), k + from, (size_t)n);
    }
    memcpy(b + tree_at, tree, length);
    uint8_t *a = b + arguments; // the structure boot_args
    a[0] = 2; a[2] = 2;
    set64(a + 8, base); set64(a + 16, physical); set64(a + 24, memory); set64(a + 32, physical + size);
    set64(a + 40, FRAMES); set64(a + 48, 1); set64(a + 56, (width * 4 + 63) & ~63u); set64(a + 64, width); set64(a + 72, height); set64(a + 80, 32);
    set64(a + 96, base + tree_at); set32(a + 104, (uint32_t)length);
    memcpy(a + 108, line, strlen(line));
    set64(a + 728, memory);
    uint8_t s[32]; // ldr x0, arguments; ldr x1, entry; br x1; nop
    set32(s, 0x58000080); set32(s + 4, 0x580000a1); set32(s + 8, 0xd61f0020); set32(s + 12, 0xd503201f);
    set64(s + 16, physical + arguments); set64(s + 24, at - base + physical);
    why = "the kernel's files can't be written";
    ok = save(image, b, (size_t)size) && save(start, s, sizeof s);
    *address = physical; *entry = START;
end:
    if (!ok && error && error_size) snprintf(error, error_size, "%s", why);
    free(apple); free(tree); free(b);
    return ok;
}
