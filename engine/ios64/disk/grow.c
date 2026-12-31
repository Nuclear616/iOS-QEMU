// Makes the HFS+ volume of a device larger without touching its files, after Apple's technical note 1150.
#include <errno.h>
#include <fcntl.h>
#include <stdlib.h>
#include <sys/stat.h>
#include <unistd.h>
#include "internal.h"
#include "ios64disk.h"

enum { BS = 4096, HEADER = 512, PER_BLOCK = BS * 8, TOTAL = 44, FREE = 48, MAP = 112, EXTENTS = MAP + 16, EXTENT_COUNT = 8 };

static void set32(uint8_t *p, uint32_t v) { for (int i = 0; i < 4; i++) p[i] = (uint8_t)(v >> (24 - 8 * i)); }
static bool get(int fd, void *b, size_t n, uint64_t at) { return pread(fd, b, n, (off_t)at) == (ssize_t)n; }
static bool put(int fd, const void *b, size_t n, uint64_t at) { return pwrite(fd, b, n, (off_t)at) == (ssize_t)n; }

// Marks blocks in the map as used or free. The map is a file, whose places the header has.
static bool mark(int fd, const uint8_t *header, uint32_t block, uint32_t count, bool used) {
    uint8_t part[BS];
    for (uint32_t i = 0; i < EXTENT_COUNT; i++) if (be32(header + EXTENTS + 8 * i + 4) > (UINT32_MAX >> 1)) return false;
    while (count) {
        uint32_t piece = block / PER_BLOCK, at = 0;
        for (uint32_t i = 0; i < EXTENT_COUNT && !at; i++) {
            uint32_t start = be32(header + EXTENTS + 8 * i), size = be32(header + EXTENTS + 8 * i + 4);
            if (piece < size) at = start + piece; else piece -= size;
        }
        if (!at || !get(fd, part, BS, (uint64_t)at * BS)) return false;
        for (; count; block++, count--) {
            uint32_t bit = block % PER_BLOCK;
            if (used) part[bit / 8] |= 0x80 >> bit % 8; else part[bit / 8] &= (uint8_t)~(0x80 >> bit % 8);
            if (bit == PER_BLOCK - 1) { block++; count--; break; }
        }
        if (!put(fd, part, BS, (uint64_t)at * BS)) return false;
    }
    return true;
}

// The journal must have nothing left to write: that would bring the old header back. Without one, the volume must have been
// unmounted.
static bool is_clean(int fd, const uint8_t *header) {
    uint8_t info[52], journal[48];
    uint32_t attributes = be32(header + 4);
    if (attributes & 1u << 11) return false; // damaged
    if (!(attributes & 1u << 13)) return attributes & 1u << 8;
    if (!get(fd, info, sizeof info, (uint64_t)be32(header + 12) * BS)) return false;
    if (be32(info) & 4) return attributes & 1u << 8; // It is still to be made.
    if (!(be32(info) & 1) || !get(fd, journal, sizeof journal, be64(info + 36))) return false;
    // The kernel writes it in its own order of bytes.
    return le32(journal) == 0x4A4E4C78 && le64(journal + 8) == le64(journal + 16);
}

bool i64_grow(const char *path, uint64_t size, char *error, size_t error_size) {
    uint8_t h[HEADER], zeros[BS] = { 0 };
    const char *why = NULL;
    struct stat info;
    int fd = open(path, O_RDWR | O_CLOEXEC);
    if (fd < 0 || fstat(fd, &info) || !get(fd, h, HEADER, 1024)) { why = strerror(errno); goto end; }
    if ((memcmp(h, "HX\0\5", 4) && memcmp(h, "H+\0\4", 4)) || be32(h + 40) != BS) { why = "it has another format"; goto end; }
    uint64_t total = size / BS;
    uint32_t old = be32(h + TOTAL), map_blocks = be32(h + MAP + 12), slot = 0, sum = 0;
    if (total <= old) goto end; // It is large enough.
    if (total > UINT32_MAX || size % BS || (uint64_t)info.st_size < (uint64_t)old * BS) { why = "it can't have this size"; goto end; }
    if (!is_clean(fd, h)) { why = "the device didn't turn itself off the last time"; goto end; }
    for (; slot < EXTENT_COUNT && be32(h + EXTENTS + 8 * slot + 4); slot++) sum += be32(h + EXTENTS + 8 * slot + 4);
    if (sum != map_blocks || (uint64_t)map_blocks * PER_BLOCK < old) { why = "its map is unusual"; goto end; }
    uint32_t needed = (uint32_t)((total + PER_BLOCK - 1) / PER_BLOCK), more = needed > map_blocks ? needed - map_blocks : 0;
    if (slot == EXTENT_COUNT && more) { why = "its map is unusual"; goto end; }

    // Until the header is there, the volume stays the old one: nothing here changes what it uses. The map goes on where the
    // old volume ended.
    if ((uint64_t)info.st_size < size && ftruncate(fd, (off_t)size)) { why = strerror(errno); goto end; }
    for (uint32_t i = 0; i < more; i++) if (!put(fd, zeros, BS, (uint64_t)(old + i) * BS)) { why = strerror(errno); goto end; }
    if (more) {
        set32(h + EXTENTS + 8 * slot, old);
        set32(h + EXTENTS + 8 * slot + 4, more);
        uint64_t bytes = (uint64_t)needed * BS;
        set32(h + MAP, (uint32_t)(bytes >> 32));
        set32(h + MAP + 4, (uint32_t)bytes);
        set32(h + MAP + 12, needed);
    }
    set32(h + TOTAL, (uint32_t)total);
    // The end of the old volume with the copy of the header becomes free, and that of the new one is used.
    set32(h + FREE, be32(h + FREE) + (uint32_t)(total - old) - more);
    if ((more && !mark(fd, h, old, more, true)) || !mark(fd, h, (uint32_t)total - 1, 1, true) ||
        !put(fd, h, HEADER, size - 1024) || fsync(fd) || !put(fd, h, HEADER, 1024) || fsync(fd) || !mark(fd, h, old - 1, 1, false)) {
        why = "it can't be written";
    }
end:
    if (why && error_size) { strncpy(error, why, error_size - 1); error[error_size - 1] = 0; }
    if (fd >= 0) close(fd);
    return !why;
}
