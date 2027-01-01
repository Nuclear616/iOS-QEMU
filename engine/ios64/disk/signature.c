// Apple's code signatures have a hash of every page of a file. Whoever changes a page has to change its hash as well.
#include "internal.h"
#include "ios64disk.h"

#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/stat.h>
#include <unistd.h>

// ---- SHA-1 and SHA-256 ----

static uint32_t left(uint32_t v, int n) { return v << n | v >> (32 - n); }
static uint32_t right(uint32_t v, int n) { return v >> n | v << (32 - n); }

static void round1(uint32_t *h, const uint8_t *b) {
    uint32_t w[80], a = h[0], c1 = h[1], c = h[2], d = h[3], e = h[4];
    for (int i = 0; i < 16; i++) w[i] = be32(b + 4 * i);
    for (int i = 16; i < 80; i++) w[i] = left(w[i - 3] ^ w[i - 8] ^ w[i - 14] ^ w[i - 16], 1);
    for (int i = 0; i < 80; i++) {
        uint32_t f = i < 20 ? (c1 & c) | (~c1 & d) : i < 40 || i >= 60 ? c1 ^ c ^ d : (c1 & c) | (c1 & d) | (c & d);
        uint32_t k = i < 20 ? 0x5a827999 : i < 40 ? 0x6ed9eba1 : i < 60 ? 0x8f1bbcdc : 0xca62c1d6;
        uint32_t t = left(a, 5) + f + e + k + w[i];
        e = d; d = c; c = left(c1, 30); c1 = a; a = t;
    }
    h[0] += a; h[1] += c1; h[2] += c; h[3] += d; h[4] += e;
}

static const uint32_t K[64] = {
    0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5, 0xd807aa98, 0x12835b01, 0x243185be,
    0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174, 0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa,
    0x5cb0a9dc, 0x76f988da, 0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967, 0x27b70a85,
    0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85, 0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3,
    0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070, 0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f,
    0x682e6ff3, 0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2
};

static void round256(uint32_t *h, const uint8_t *b) {
    uint32_t w[64], s[8];
    for (int i = 0; i < 16; i++) w[i] = be32(b + 4 * i);
    for (int i = 16; i < 64; i++) {
        uint32_t x = w[i - 15], y = w[i - 2];
        w[i] = w[i - 16] + (right(x, 7) ^ right(x, 18) ^ x >> 3) + w[i - 7] + (right(y, 17) ^ right(y, 19) ^ y >> 10);
    }
    memcpy(s, h, sizeof s);
    for (int i = 0; i < 64; i++) {
        uint32_t t = s[7] + (right(s[4], 6) ^ right(s[4], 11) ^ right(s[4], 25)) + ((s[4] & s[5]) ^ (~s[4] & s[6])) + K[i] + w[i];
        uint32_t u = (right(s[0], 2) ^ right(s[0], 13) ^ right(s[0], 22)) + ((s[0] & s[1]) ^ (s[0] & s[2]) ^ (s[1] & s[2]));
        memmove(s + 1, s, 7 * sizeof *s);
        s[4] += t; s[0] = t + u;
    }
    for (int i = 0; i < 8; i++) h[i] += s[i];
}

static void hash(int kind, const uint8_t *b, size_t size, uint8_t *to) {
    uint32_t h[8] = { 0x67452301, 0xefcdab89, 0x98badcfe, 0x10325476, 0xc3d2e1f0 };
    static const uint32_t FIRST[8] = { 0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19 };
    void (*next)(uint32_t *, const uint8_t *) = kind == 1 ? round1 : round256;
    if (kind != 1) memcpy(h, FIRST, sizeof h);
    size_t at = 0;
    for (; size - at >= 64; at += 64) next(h, b + at);
    uint8_t last[128] = { 0 };
    size_t rest = size - at, room = rest < 56 ? 64 : 128;
    memcpy(last, b + at, rest);
    last[rest] = 0x80;
    for (int i = 0; i < 8; i++) last[room - 1 - i] = (uint8_t)((uint64_t)size << 3 >> 8 * i);
    next(h, last);
    if (room == 128) next(h, last + 64);
    for (int i = 0; i < (kind == 1 ? 20 : 32); i++) to[i] = (uint8_t)(h[i / 4] >> 8 * (3 - i % 4));
}

// ---- The lists of hashes in a signature ----

typedef struct {
    size_t hashes; // from the start of the signature
    uint32_t pages, page, size;
    uint64_t limit;
    int kind;
} directory;

// Reads the directories of a signature. Returns how many there are, 0 when it can't be read.
static int read_directories(const uint8_t *s, size_t size, directory *out, int room) {
    if (size < 12 || be32(s) != 0xfade0cc0) return 0;
    uint32_t count = be32(s + 8);
    int n = 0;
    if (count > 64 || 12 + 8ull * count > size) return 0;
    for (uint32_t i = 0; i < count; i++) {
        uint32_t at = be32(s + 12 + 8 * i + 4);
        if (at > size - 4) return 0;
        const uint8_t *c = s + at;
        if (be32(c) != 0xfade0c02) continue;
        if (size - at < 44) return 0;
        directory d = { at + (size_t)be32(c + 16), be32(c + 28), 0, c[36], be32(c + 32), c[37] };
        if (n == room || c[39] < 12 || c[39] > 16 || (d.kind != 1 && d.kind != 2 && d.kind != 3) || d.size > (d.kind == 1 ? 20 : 32)) return 0;
        d.page = 1u << c[39];
        if (d.hashes > size || (uint64_t)d.pages * d.size > size - d.hashes || d.pages != (d.limit + d.page - 1) / d.page) return 0;
        out[n++] = d;
    }
    return n;
}

// ---- A Mach-O file in memory ----

static const uint8_t *command(const uint8_t *b, size_t size, uint32_t kind, const uint8_t *after) {
    if (size < 32 || le32(b) != 0xfeedfacf) return NULL;
    size_t at = 32;
    for (uint32_t i = 0; i < le32(b + 16); i++) {
        if (at + 8 > size) return NULL;
        uint32_t n = le32(b + at + 4);
        if (n < 8 || n > size - at) return NULL;
        if (le32(b + at) == kind && (!after || b + at > after)) return b + at;
        at += n;
    }
    return NULL;
}

bool i64_section(const void *file, size_t size, const char *name, size_t *offset, size_t *length) {
    const uint8_t *b = file, *c = NULL;
    while ((c = command(b, size, 0x19, c))) {
        uint32_t count = le32(c + 4) < 72 ? 0 : le32(c + 64);
        if (72 + 80ull * count > le32(c + 4)) return false;
        for (uint32_t i = 0; i < count; i++) {
            const uint8_t *s = c + 72 + 80 * i;
            if (strncmp((const char *)s, name, 16)) continue;
            uint64_t n = le64(s + 40), at = le32(s + 48);
            if (at > size || n > size - at) return false;
            *offset = (size_t)at; *length = (size_t)n;
            return true;
        }
    }
    return false;
}

bool i64_sign(void *file, size_t size) {
    uint8_t *b = file;
    const uint8_t *c = command(b, size, 0x1d, NULL);
    directory d[4];
    if (!c || le32(c + 4) < 16) return false;
    size_t at = le32(c + 8);
    int count = at < size ? read_directories(b + at, size - at, d, 4) : 0;
    for (int i = 0; i < count; i++) {
        if (d[i].limit > size) return false;
        for (uint32_t p = 0; p < d[i].pages; p++) {
            uint8_t h[32];
            size_t from = (size_t)p * d[i].page, n = d[i].limit - from < d[i].page ? (size_t)d[i].limit - from : d[i].page;
            hash(d[i].kind, b + from, n, h);
            memcpy(b + at + d[i].hashes + (size_t)p * d[i].size, h, d[i].size);
        }
    }
    return count > 0;
}

// ---- The shared cache ----

// The list of changes: "I64E", the number of changes (4 bytes), the cache's identifier (16) and size (8). Then for each
// its place in the file (8), its size (4), and the bytes. All numbers are little-endian.
enum { HEAD = 32 };

static bool contents(const i64_node *n, uint64_t at, void *to, size_t size) {
    return i64_extents_read(n->image, n->extents, n->extent_count, at, to, size);
}

bool i64_change_cache(i64_disk *d, const char *path, const void *changes, size_t changes_size) {
    const uint8_t *e = changes, *end = e + changes_size;
    i64_node *n = i64_find(d, path);
    if (n && n->link) n = n->link;
    uint8_t head[0x68], *signature = NULL, *page = NULL;
    directory list[4];
    int count = 0;
    bool ok = false;
    if (!n || !S_ISREG(n->mode) || n->packing || !n->extent_count || n->patch_count || n->size < sizeof head || !contents(n, 0, head, sizeof head))
        return i64_fail(d, "%s can't be read", path);
    if (changes_size < HEAD || memcmp(e, "I64E", 4)) return i64_fail(d, "the list of changes is damaged");
    if (memcmp(e + 8, head + 0x58, 16) || le64(e + 24) != n->size) return i64_fail(d, "the changes are for another version of iOS");
    uint64_t at = le64(head + 40), size = le64(head + 48);
    if (at > n->size || size > n->size - at || size > 64 << 20) return i64_fail(d, "the signature of %s is damaged", path);
    if (!(signature = malloc((size_t)size + 1)) || !(page = malloc(65536))) { i64_fail(d, "out of memory"); goto end; }
    if (!contents(n, at, signature, (size_t)size) || !(count = read_directories(signature, (size_t)size, list, 4))) { i64_fail(d, "the signature of %s can't be read", path); goto end; }

    uint32_t total = le32(e + 4);
    const uint8_t *p = e + HEAD;
    for (uint32_t i = 0; i < total; i++) {
        if (end - p < 12 || le32(p + 8) > (size_t)(end - p - 12)) { i64_fail(d, "the list of changes is damaged"); goto end; }
        uint64_t to = le64(p);
        uint32_t k = le32(p + 8);
        if (to > at || k > at - to) { i64_fail(d, "the list of changes is damaged"); goto end; }
        if (!i64_patch(d, path, to, p + 12, k)) goto end;
        p += 12 + k;
    }
    // The hashes of the pages with changes. One that doesn't match before means that this isn't Apple's file.
    for (int i = 0; i < count; i++) {
        const uint8_t *q = e + HEAD;
        for (uint32_t j = 0; j < total; j++, q += 12 + le32(q + 8)) {
            uint64_t first = le64(q) / list[i].page, last = (le64(q) + le32(q + 8) - 1) / list[i].page;
            for (uint64_t g = first; le32(q + 8) && g <= last; g++) {
                uint64_t from = g * list[i].page;
                size_t length = list[i].limit - from < list[i].page ? (size_t)(list[i].limit - from) : list[i].page;
                uint8_t h[32], *old = signature + list[i].hashes + (size_t)g * list[i].size;
                bool seen = false;
                for (const uint8_t *o = e + HEAD; o < q; o += 12 + le32(o + 8)) // another change was in this page
                    if (le32(o + 8) && le64(o) / list[i].page <= g && (le64(o) + le32(o + 8) - 1) / list[i].page >= g) seen = true;
                if (seen) continue;
                if (g >= list[i].pages || !contents(n, from, page, length)) { i64_fail(d, "%s can't be read", path); goto end; }
                hash(list[i].kind, page, length, h);
                if (memcmp(h, old, list[i].size)) { i64_fail(d, "%s is damaged", path); goto end; }
                const uint8_t *o = e + HEAD;
                for (uint32_t m = 0; m < total; m++, o += 12 + le32(o + 8)) {
                    uint64_t a = le64(o), b = a + le32(o + 8);
                    for (uint64_t x = a > from ? a : from; x < b && x < from + length; x++) page[x - from] = o[12 + (x - a)];
                }
                hash(list[i].kind, page, length, h);
                if (!i64_patch(d, path, at + (uint64_t)(old - signature), h, list[i].size)) goto end;
            }
        }
    }
    ok = true;
end:
    free(signature); free(page);
    return ok;
}

// The same for a device that is set up, with the list of a later version of the app. The blocks of that file are in one piece, as
// i64_write() puts them. This looks for it by its identifier, and checks each page against the file's own signature.
typedef struct { int fd; uint64_t start, size; } placed;

static bool place_read(const placed *f, uint64_t at, void *to, size_t size) {
    return at <= f->size && size <= f->size - at && pread(f->fd, to, size, (off_t)(f->start + at)) == (ssize_t)size;
}

static bool find_cache(placed *f, const uint8_t *e) {
    enum { STEP = 4096, PIECE = 1 << 20 };
    uint8_t *b = malloc(PIECE);
    ssize_t got;
    bool found = false;
    for (uint64_t at = 0; b && !found && (got = pread(f->fd, b, PIECE, (off_t)at)) >= STEP; at += PIECE)
        for (ssize_t i = 0; i + STEP <= got && !found; i += STEP)
            if (!memcmp(b + i, "dyld_v1", 7) && !memcmp(b + i + 0x58, e + 8, 16)) { f->start = at + (uint64_t)i; found = true; }
    free(b);
    return found;
}

// The new contents of the page at `from`, with every change in it. `same` tells whether they are there already.
static bool renewed(const placed *f, const uint8_t *e, uint32_t total, uint64_t from, size_t length, uint8_t *old, uint8_t *page, bool *same) {
    if (!place_read(f, from, old, length)) return false;
    memcpy(page, old, length);
    const uint8_t *o = e + HEAD;
    for (uint32_t m = 0; m < total; m++, o += 12 + le32(o + 8)) {
        uint64_t a = le64(o), b = a + le32(o + 8);
        for (uint64_t x = a > from ? a : from; x < b && x < from + length; x++) page[x - from] = o[12 + (x - a)];
    }
    *same = !memcmp(old, page, length);
    return true;
}

bool i64_renew_cache(const char *disk, const void *changes, size_t changes_size) {
    const uint8_t *e = changes, *end = e + changes_size;
    placed f = { open(disk, O_RDWR), 0, 0 };
    uint8_t head[0x68], *signature = NULL, *old = NULL, *page = NULL;
    directory list[4];
    int count = 0;
    bool ok = false;
    if (f.fd < 0) return false;
    if (changes_size < HEAD || memcmp(e, "I64E", 4) || !find_cache(&f, e)) goto end;
    f.size = le64(e + 24);
    if (!place_read(&f, 0, head, sizeof head)) goto end;
    uint64_t at = le64(head + 40), size = le64(head + 48);
    if (at > f.size || size > f.size - at || size > 64 << 20) goto end;
    if (!(signature = malloc((size_t)size + 1)) || !(old = malloc(65536)) || !(page = malloc(65536))) goto end;
    if (!place_read(&f, at, signature, (size_t)size) || !(count = read_directories(signature, (size_t)size, list, 4))) goto end;
    uint32_t total = le32(e + 4);
    const uint8_t *p = e + HEAD;
    for (uint32_t i = 0; i < total; i++) {
        if (end - p < 12 || le32(p + 8) > (size_t)(end - p - 12)) goto end;
        if (le64(p) > at || le32(p + 8) > at - le64(p)) goto end;
        p += 12 + le32(p + 8);
    }
    // First only look. Then write the pages, and their hashes last. If that is cut off, the next time goes on with it.
    for (int pass = 0; pass < 3; pass++) for (int i = 0; i < count; i++) {
        const uint8_t *q = e + HEAD;
        for (uint32_t j = 0; j < total; j++, q += 12 + le32(q + 8)) {
            uint64_t first = le64(q) / list[i].page, last = (le64(q) + le32(q + 8) - 1) / list[i].page;
            for (uint64_t g = first; le32(q + 8) && g <= last; g++) {
                uint64_t from = g * list[i].page;
                if (g >= list[i].pages || list[i].page > 65536) goto end;
                size_t length = list[i].limit - from < list[i].page ? (size_t)(list[i].limit - from) : list[i].page;
                uint8_t h[32], *known = signature + list[i].hashes + (size_t)g * list[i].size;
                bool same;
                if (!renewed(&f, e, total, from, length, old, page, &same)) goto end;
                if (pass == 0) {
                    hash(list[i].kind, old, length, h);
                    if (!same && memcmp(h, known, list[i].size)) goto end;
                } else if (pass == 1) {
                    if (!same && pwrite(f.fd, page, length, (off_t)(f.start + from)) != (ssize_t)length) goto end;
                } else {
                    hash(list[i].kind, page, length, h);
                    if (memcmp(h, known, list[i].size) &&
                        pwrite(f.fd, h, list[i].size, (off_t)(f.start + at + (uint64_t)(known - signature))) != (ssize_t)list[i].size) goto end;
                }
            }
        }
    }
    ok = !fsync(f.fd);
end:
    free(signature); free(old); free(page);
    close(f.fd);
    return ok;
}

// The list for several files: "I64P" and their number (4), then for each its name (64), the size of its list (4) and the list.
bool i64_change_caches(i64_disk *d, const char *folder, const void *changes, size_t size) {
    const uint8_t *p = changes, *end = p + size;
    if (size < 8 || memcmp(p, "I64P", 4)) return i64_fail(d, "the list of changes is damaged");
    uint32_t count = le32(p + 4);
    for (p += 8; count--; ) {
        char path[1024];
        if (end - p < 68 || p[63] || le32(p + 64) > (size_t)(end - p - 68)) return i64_fail(d, "the list of changes is damaged");
        snprintf(path, sizeof path, "%s/%s", folder, (const char *)p);
        if (!i64_change_cache(d, path, p + 68, le32(p + 64))) return false;
        p += 68 + le32(p + 64);
    }
    return true;
}

bool i64_load_library(void *file, size_t size, const char *library) {
    enum { SEGMENT = 0x19, WEAK = 0x80000018, ID = 24 };
    uint8_t *b = file;
    size_t name = strlen(library) + 1, length = (ID + name + 7) & ~(size_t)7;
    if (size < 32 || le32(b) != 0xfeedfacf) return false;
    uint32_t count = le32(b + 16), all = le32(b + 20);
    size_t at = 32, first = size;
    if (all > size - 32) return false;
    for (uint32_t i = 0; i < count; i++) {
        uint32_t kind, step;
        if (at + 8 > 32 + (size_t)all || (step = le32(b + at + 4)) < 8 || step > 32 + (size_t)all - at) return false;
        kind = le32(b + at);
        if (kind == WEAK && step > ID && le32(b + at + 8) < step && !strncmp((char *)b + at + le32(b + at + 8), library, step - le32(b + at + 8))) return true;
        if (kind == SEGMENT && step >= 72) for (uint32_t k = 0, n = le32(b + at + 64); k < n && 72 + 80 * (size_t)(k + 1) <= step; k++) {
            size_t section = le32(b + at + 72 + 80 * (size_t)k + 48);
            if (section && section < first) first = section;
        }
        at += step;
    }
    if (at != 32 + (size_t)all || at + length > first) return false;
    for (size_t i = 0; i < length; i++) if (b[at + i]) return false; // Something uses the space.
    // Any version will do: iOS 11 leaves a library out without a word if it is older than asked for.
    const uint32_t command[6] = { WEAK, (uint32_t)length, ID, 2, 0, 0 };
    for (int i = 0; i < 6; i++) for (int k = 0; k < 4; k++) b[at + 4 * (size_t)i + (size_t)k] = (uint8_t)(command[i] >> 8 * k);
    memcpy(b + at + ID, library, name);
    count++; all += (uint32_t)length;
    for (int k = 0; k < 4; k++) { b[16 + k] = (uint8_t)(count >> 8 * k); b[20 + k] = (uint8_t)(all >> 8 * k); }
    return true;
}
