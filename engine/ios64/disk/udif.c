// Random access to the contents of an Apple disk image, compressed (UDIF) or not
#include "internal.h"
#include "ios64disk.h"

#include <fcntl.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>
#include <zlib.h>

#ifdef __APPLE__
#include <compression.h>
#else
#include <lzfse.h>
#endif

enum { SECTOR = 512, SLOTS = 48, LARGEST = 64 << 20 };

typedef struct {
    uint32_t type;
    uint64_t start, bytes, at, length; // in bytes: the place on the disk, and in the file
} chunk;

struct i64_image {
    int fd;
    char *path;
    uint64_t base, partition, partition_size;
    chunk *chunks;
    size_t count, room;
    struct { size_t index; uint8_t *data; uint64_t used; } slot[SLOTS];
    uint64_t clock;
    uint8_t *packed;
    size_t packed_room;
};

static bool all(int fd, void *to, size_t size, uint64_t at) {
    for (uint8_t *p = to; size;) {
        ssize_t n = pread(fd, p, size < 1 << 26 ? size : 1 << 26, (off_t)at);
        if (n <= 0) return false;
        p += n; at += (uint64_t)n; size -= (size_t)n;
    }
    return true;
}

size_t i64_unpack_lzfse(void *to, size_t room, const void *from, size_t size) {
#ifdef __APPLE__
    return compression_decode_buffer(to, room, from, size, NULL, COMPRESSION_LZFSE);
#else
    return lzfse_decode_buffer(to, room, from, size, NULL);
#endif
}

size_t i64_unpack_zlib(void *to, size_t room, const void *from, size_t size) {
    uLongf n = room;
    return uncompress(to, &n, from, size) == Z_OK ? n : 0;
}

static int by_start(const void *a, const void *b) {
    const chunk *x = a, *y = b;
    return x->start < y->start ? -1 : x->start > y->start;
}

// One table of chunks ("mish"), as it lies base64-coded in the image's property list
static bool table(i64_image *im, const uint8_t *m, size_t size, uint64_t data_fork, uint64_t limit) {
    if (size < 204 || be32(m) != 0x6d697368) return false;
    uint64_t first = be64(m + 8), n = be32(m + 200);
    if (n > (size - 204) / 40 || first > UINT64_MAX / SECTOR / 4) return false;
    for (uint64_t i = 0; i < n; i++) {
        const uint8_t *e = m + 204 + 40 * i;
        chunk c = { be32(e), 0, 0, 0, be64(e + 32) };
        uint64_t sector = be64(e + 8), sectors = be64(e + 16), at = be64(e + 24);
        if (c.type == 0xffffffff || c.type == 0x7ffffffe || !sectors) continue;
        if (sector > UINT64_MAX / SECTOR / 4 || sectors > UINT64_MAX / SECTOR / 4) return false;
        c.start = (first + sector) * SECTOR; c.bytes = sectors * SECTOR;
        if (c.type != 0 && c.type != 2) {
            if (at > limit || data_fork > limit - at || c.length > limit - at - data_fork) return false;
            if (c.bytes > LARGEST && c.type != 1) return false;
            c.at = im->base + data_fork + at;
        }
        if (im->count == im->room) {
            size_t room = im->room ? im->room * 2 : 4096;
            chunk *p = realloc(im->chunks, room * sizeof *p);
            if (!p) return false;
            im->chunks = p; im->room = room;
        }
        im->chunks[im->count++] = c;
    }
    return true;
}

static size_t base64(const char *s, const char *end, uint8_t *out) {
    uint32_t v = 0; int bits = 0; uint8_t *o = out;
    for (; s < end; s++) {
        int c = *s, d = c >= 'A' && c <= 'Z' ? c - 'A' : c >= 'a' && c <= 'z' ? c - 'a' + 26 : c >= '0' && c <= '9' ? c - '0' + 52 : c == '+' ? 62 : c == '/' ? 63 : -1;
        if (d < 0) continue;
        v = v << 6 | (uint32_t)d; bits += 6;
        if (bits >= 8) { bits -= 8; *o++ = (uint8_t)(v >> bits); }
    }
    return (size_t)(o - out);
}

static bool tables(i64_image *im, char *xml, size_t size, uint64_t data_fork, uint64_t limit) {
    char *end = xml + size, *p = memmem(xml, size, "<key>blkx</key>", 15);
    if (!p) return false;
    char *stop = memmem(p, (size_t)(end - p), "</array>", 8);
    if (!stop) return false;
    while ((p = memmem(p, (size_t)(stop - p), "<data>", 6))) {
        p += 6;
        char *q = memmem(p, (size_t)(stop - p), "</data>", 7);
        if (!q) return false;
        size_t n = base64(p, q, (uint8_t *)p); // the decoded bytes never reach the part that is still to be read
        if (!table(im, (uint8_t *)p, n, data_fork, limit)) return false;
        p = q;
    }
    return im->count > 0;
}

static bool disk_read(i64_image *im, uint64_t at, void *to, size_t size) {
    uint8_t *out = to;
    while (size) {
        size_t lo = 0, hi = im->count;
        while (lo < hi) { size_t mid = (lo + hi) / 2; if (im->chunks[mid].start <= at) lo = mid + 1; else hi = mid; }
        if (!lo) return false;
        chunk *c = &im->chunks[lo - 1];
        uint64_t in = at - c->start;
        if (in >= c->bytes) return false;
        size_t n = c->bytes - in < size ? (size_t)(c->bytes - in) : size;
        if (c->type == 0 || c->type == 2) memset(out, 0, n);
        else if (c->type == 1) {
            if (in + n > c->length || !all(im->fd, out, n, c->at + in)) return false;
        } else {
            int s = -1, old = 0;
            for (int i = 0; i < SLOTS; i++) {
                if (im->slot[i].data && im->slot[i].index == lo) { s = i; break; }
                if (im->slot[i].used < im->slot[old].used) old = i;
            }
            if (s < 0) {
                s = old;
                if (c->length > LARGEST) return false;
                if (im->packed_room < c->length) {
                    uint8_t *p = realloc(im->packed, (size_t)c->length);
                    if (!p) return false;
                    im->packed = p; im->packed_room = (size_t)c->length;
                }
                free(im->slot[s].data);
                im->slot[s].index = 0;
                im->slot[s].data = malloc((size_t)c->bytes + 1);
                if (!im->slot[s].data || !all(im->fd, im->packed, (size_t)c->length, c->at)) return false;
                size_t got = c->type == 0x80000007 ? i64_unpack_lzfse(im->slot[s].data, (size_t)c->bytes + 1, im->packed, (size_t)c->length)
                    : c->type == 0x80000005 ? i64_unpack_zlib(im->slot[s].data, (size_t)c->bytes, im->packed, (size_t)c->length) : 0;
                if (got != c->bytes) return false;
                im->slot[s].index = lo;
            }
            im->slot[s].used = ++im->clock;
            memcpy(out, im->slot[s].data + in, n);
        }
        out += n; at += n; size -= n;
    }
    return true;
}

bool i64_image_read(i64_image *im, uint64_t at, void *to, size_t size) {
    return at <= im->partition_size && size <= im->partition_size - at && disk_read(im, im->partition + at, to, size);
}

// The partition with APFS from the disk's table
static bool partition(i64_image *im) {
    static const uint8_t APFS[16] = { 0xef, 0x57, 0x34, 0x7c, 0, 0, 0xaa, 0x11, 0xaa, 0x11, 0, 0x30, 0x65, 0x43, 0xec, 0xac };
    uint8_t h[4096];
    for (int size = 512; size <= 4096; size *= 8) {
        if (!disk_read(im, (uint64_t)size, h, 512) || memcmp(h, "EFI PART", 8)) continue;
        uint64_t at = le64(h + 72) * (uint64_t)size; uint32_t n = le32(h + 80), each = le32(h + 84);
        if (each < 128 || each > sizeof h || n > 1024) return false;
        for (uint32_t i = 0; i < n; i++) {
            if (!disk_read(im, at + (uint64_t)i * each, h, each)) return false;
            if (memcmp(h, APFS, 16)) continue;
            uint64_t first = le64(h + 32), last = le64(h + 40);
            if (last < first || last > UINT64_MAX / 8192) return false;
            im->partition = first * (uint64_t)size; im->partition_size = (last - first + 1) * (uint64_t)size;
            return true;
        }
        return false;
    }
    // no table: the volume itself
    chunk *c = &im->chunks[im->count - 1];
    im->partition = 0; im->partition_size = c->start + c->bytes;
    return true;
}

i64_image *i64_image_open(const char *path, uint64_t offset, uint64_t length, const char **why) {
    i64_image *im = calloc(1, sizeof *im);
    if (!im) { *why = "out of memory"; return NULL; }
    char *xml = NULL;
    struct stat st;
    uint8_t k[512];
    im->fd = open(path, O_RDONLY | O_CLOEXEC);
    *why = "the disk image can't be read";
    if (!(im->path = strdup(path)) || im->fd < 0 || fstat(im->fd, &st) || (uint64_t)st.st_size < offset) goto bad;
    if (!length) length = (uint64_t)st.st_size - offset;
    if (length < 512 || length > (uint64_t)st.st_size - offset || !all(im->fd, k, 512, offset + length - 512)) goto bad;
    im->base = offset;
    if (memcmp(k, "koly", 4)) { // or the volume as it is
        *why = "this isn't a disk image";
        if (!all(im->fd, k, 512, offset) || memcmp(k + 32, "NXSB", 4) || !(im->chunks = malloc(sizeof(chunk)))) goto bad;
        im->chunks[0] = (chunk){ 1, 0, length, offset, length };
        im->count = im->room = 1; im->partition_size = length;
        return im;
    }
    uint64_t data_fork = be64(k + 24), at = be64(k + 216), size = be64(k + 224);
    if (at > length || size > length - at || size > 256 << 20 || !(xml = malloc((size_t)size + 1)) || !all(im->fd, xml, (size_t)size, offset + at)) goto bad;
    *why = "the disk image's tables are damaged";
    if (!tables(im, xml, (size_t)size, data_fork, length)) goto bad;
    qsort(im->chunks, im->count, sizeof(chunk), by_start);
    if (!partition(im)) { *why = "the disk image has no APFS partition"; goto bad; }
    free(xml);
    return im;
bad:
    free(xml);
    i64_image_close(im);
    return NULL;
}

void i64_image_close(i64_image *im) {
    if (!im) return;
    if (im->fd >= 0) close(im->fd);
    for (int i = 0; i < SLOTS; i++) free(im->slot[i].data);
    free(im->packed); free(im->chunks); free(im->path); free(im);
}

void i64_image_delete(i64_image *im) {
    // The space is free only when nobody has the file open any more.
    if (im->fd >= 0) close(im->fd);
    im->fd = -1;
    unlink(im->path);
}

// ---- Where a file lies in a ZIP archive ----

static bool at_end(int fd, uint64_t size, uint8_t *b, size_t n) { return size >= n && pread(fd, b, n, (off_t)(size - n)) == (ssize_t)n; }

typedef struct { uint64_t at, packed, size; uint32_t sum; int method; } member;

static bool find_member(int fd, const char *name, member *out) {
    struct stat st;
    enum { TAIL = 65536 + 22 + 20 };
    uint8_t *b = malloc(TAIL), *list = NULL, h[56];
    bool found = false;
    if (!b || fstat(fd, &st)) goto end;
    uint64_t size = (uint64_t)st.st_size, at, bytes;
    size_t n = size < TAIL ? (size_t)size : TAIL, p;
    if (n < 22 || !at_end(fd, size, b, n)) goto end;
    for (p = n - 22; memcmp(b + p, "PK\5\6", 4); p--) if (!p) goto end;
    bytes = le32(b + p + 12); at = le32(b + p + 16);
    if (p >= 20 && !memcmp(b + p - 20, "PK\6\7", 4)) { // the larger numbers of ZIP64
        if (pread(fd, h, 56, (off_t)le64(b + p - 12)) != 56 || memcmp(h, "PK\6\6", 4)) goto end;
        bytes = le64(h + 40); at = le64(h + 48);
    }
    if (bytes > 1 << 28 || at > size || bytes > size - at || !(list = malloc((size_t)bytes + 1)) || pread(fd, list, (size_t)bytes, (off_t)at) != (ssize_t)bytes) goto end;
    for (size_t e = 0; e + 46 <= bytes && !memcmp(list + e, "PK\1\2", 4);) {
        const uint8_t *q = list + e;
        size_t names = le16(q + 28), extra = le16(q + 30);
        uint64_t packed = le32(q + 20), whole = le32(q + 24), local = le32(q + 42);
        if (e + 46 + names + extra > bytes) goto end;
        for (const uint8_t *x = q + 46 + names, *stop = x + extra; stop - x >= 4; x += 4 + le16(x + 2)) {
            const uint8_t *v = x + 4, *last = v + le16(x + 2);
            if (last > stop) goto end;
            if (le16(x) != 1) continue;
            uint64_t *fields[] = { &whole, &packed, &local };
            for (int i = 0; i < 3; i++) if (*fields[i] == 0xffffffff && last - v >= 8) { *fields[i] = le64(v); v += 8; }
        }
        if (names == strlen(name) && !memcmp(q + 46, name, names)) {
            if (pread(fd, h, 30, (off_t)local) != 30 || memcmp(h, "PK\3\4", 4)) goto end;
            *out = (member){ local + 30 + le16(h + 26) + le16(h + 28), packed, whole, le32(q + 16), le16(q + 10) };
            found = out->at <= size && packed <= size - out->at && (out->method == 8 || (!out->method && packed == whole));
            goto end;
        }
        e += 46 + names + extra + le16(q + 32);
    }
end:
    free(b); free(list);
    return found;
}

bool i64_stored_member(const char *archive, const char *name, uint64_t *offset, uint64_t *length) {
    int fd = open(archive, O_RDONLY | O_CLOEXEC);
    member m;
    bool found = fd >= 0 && find_member(fd, name, &m) && !m.method;
    if (found) { *offset = m.at; *length = m.size; }
    if (fd >= 0) close(fd);
    return found;
}

bool i64_extract_member(const char *archive, const char *name, const char *output, i64_progress progress, void *context) {
    enum { PIECE = 1 << 20 };
    int in = open(archive, O_RDONLY | O_CLOEXEC), to = -1;
    uint8_t *from = malloc(PIECE), *made = malloc(PIECE);
    member m;
    z_stream z = { 0 };
    bool ready = false, ok = false;
    uint64_t have = 0;
    if (in < 0 || !from || !made || !find_member(in, name, &m) || !(ready = inflateInit2(&z, -15) == Z_OK)) goto end;
    if ((to = open(output, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0644)) < 0) goto end;
    uLong sum = crc32(0, NULL, 0);
    int state = Z_OK;
    for (uint64_t at = 0; at < m.packed && state != Z_STREAM_END; ) {
        size_t k = m.packed - at < PIECE ? (size_t)(m.packed - at) : PIECE;
        if (!all(in, from, k, m.at + at)) goto end;
        at += k; z.next_in = from; z.avail_in = (uInt)k;
        do {
            uint8_t *whole = made;
            size_t n;
            if (m.method) {
                z.next_out = made; z.avail_out = PIECE;
                state = inflate(&z, Z_NO_FLUSH);
                if (state != Z_OK && state != Z_STREAM_END && state != Z_BUF_ERROR) goto end;
                n = PIECE - z.avail_out;
            } else { whole = from; n = k; z.avail_in = 0; }
            if (n > m.size - have) goto end;
            sum = crc32(sum, whole, (uInt)n); have += n;
            for (size_t done = 0; done < n; ) {
                ssize_t w = write(to, whole + done, n - done);
                if (w <= 0) goto end;
                done += (size_t)w;
            }
        } while (state != Z_STREAM_END && (z.avail_in || (m.method && !z.avail_out)));
        if (progress && !progress(context, (double)at / (double)m.packed)) goto end;
    }
    ok = have == m.size && sum == m.sum && (!m.method || state == Z_STREAM_END);
end:
    if (ready) inflateEnd(&z);
    if (in >= 0) close(in);
    if (to >= 0 && close(to)) ok = false;
    if (to >= 0 && !ok) unlink(output);
    free(from); free(made);
    return ok;
}
