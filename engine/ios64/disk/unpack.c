// Puts the files of a tar archive (ustar, packed with gzip) on the volume, as tar would do it as root.
#include "internal.h"
#include "ios64disk.h"

#include <stdio.h>
#include <stdlib.h>
#include <sys/stat.h>
#include <zlib.h>

enum { BLOCK = 512, LARGEST = 512 << 20 };

// The size of what is inside is at the end of a gzip file.
static uint8_t *inflated(const void *archive, size_t size, size_t *length) {
    size_t room = size < 18 ? 0 : le32((const uint8_t *)archive + size - 4);
    uint8_t *data = room && room <= LARGEST ? malloc(room) : NULL;
    if (!data) return NULL;
    z_stream z = { .next_in = (Bytef *)(uintptr_t)archive, .avail_in = (uInt)size, .next_out = data, .avail_out = (uInt)room };
    bool ok = inflateInit2(&z, 16 + MAX_WBITS) == Z_OK;
    if (ok) {
        ok = inflate(&z, Z_FINISH) == Z_STREAM_END && z.total_out == room;
        inflateEnd(&z);
    }
    if (!ok) { free(data); return NULL; }
    *length = room;
    return data;
}

static uint64_t octal(const uint8_t *field, size_t size) {
    uint64_t n = 0;
    for (size_t i = 0; i < size && field[i]; i++)
        if (field[i] >= '0' && field[i] <= '7') n = n << 3 | (uint64_t)(field[i] - '0');
    return n;
}

// Without the slash at its end, and without "./" at its start
static bool path_of(const uint8_t *header, char out[260]) {
    size_t k = 0;
    if (header[345]) {
        k = strnlen((const char *)header + 345, 155);
        memcpy(out, header + 345, k);
        out[k++] = '/';
    }
    size_t n = strnlen((const char *)header, 100);
    memcpy(out + k, header, n);
    k += n;
    while (k && out[k - 1] == '/') k--;
    out[k] = 0;
    if (!strncmp(out, "./", 2)) memmove(out, out + 2, k - 1);
    for (const char *p = out; p; p = strchr(p, '/')) {
        if (*p == '/') p++;
        if (!strncmp(p, "..", 2) && (!p[2] || p[2] == '/')) return false;
    }
    return *out && *out != '/';
}

// Makes the folder for an entry whose folder the archive doesn't have before it.
static bool make_parent(i64_disk *disk, const char *path) {
    char folder[260];
    i64_info info;
    snprintf(folder, sizeof folder, "%s", path);
    char *end = strrchr(folder, '/');
    if (!end) return true;
    *end = 0;
    return i64_stat(disk, folder, &info) || i64_make_folder(disk, folder, 0, 0, 0755);
}

bool i64_unpack(i64_disk *disk, const void *archive, size_t size) {
    size_t length = 0, at = 0;
    uint8_t *tar = inflated(archive, size, &length);
    bool ok = tar != NULL;
    if (!tar) return i64_fail(disk, "the archive is damaged");
    while (ok && at + BLOCK <= length && tar[at]) {
        const uint8_t *h = tar + at, *contents = h + BLOCK;
        char path[260], target[101] = { 0 };
        uint64_t bytes = octal(h + 124, 12);
        uint32_t uid = (uint32_t)octal(h + 108, 8), gid = (uint32_t)octal(h + 116, 8);
        uint16_t mode = (uint16_t)(octal(h + 100, 8) & 07777);
        i64_info info;
        at += BLOCK;
        if (bytes > length - at || !path_of(h, path)) { ok = i64_fail(disk, "the archive has a wrong entry"); break; }
        memcpy(target, h + 157, 100);
        if (h[156] != '5' && !make_parent(disk, path)) { ok = false; break; }
        switch (h[156]) {
        case '5': // The folders that iOS has stay as they are.
            if (!i64_stat(disk, path, &info)) ok = i64_make_folder(disk, path, uid, gid, mode);
            break;
        case '2':
            ok = i64_put(disk, path, target, strlen(target), uid, gid, S_IFLNK | 0755);
            break;
        case '1': { // Another name of a file from before: a file of its own does as well.
            size_t n = 0;
            void *same = i64_stat(disk, target, &info) ? i64_read(disk, target, &n) : NULL;
            ok = same && i64_put(disk, path, same, n, uid, gid, S_IFREG | mode);
            free(same);
            break;
        }
        case '0': case 0:
            ok = i64_put(disk, path, contents, (size_t)bytes, uid, gid, S_IFREG | mode);
            break;
        default:
            ok = i64_fail(disk, "the archive has an entry of an unknown kind");
        }
        at += (size_t)((bytes + BLOCK - 1) / BLOCK * BLOCK);
        if (at > length) at = length;
    }
    free(tar);
    return ok;
}
