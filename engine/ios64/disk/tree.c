// The tree of files in memory, and what can be changed in it before it is written
#include "internal.h"
#include "ios64disk.h"
#include "libzbitmap.h"

#include <errno.h>
#include <fcntl.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

bool i64_fail(i64_disk *d, const char *format, ...) {
    va_list a;
    va_start(a, format);
    vsnprintf(d->error, sizeof d->error, format, a);
    va_end(a);
    return false;
}

i64_node *i64_node_new(const char *name, uint16_t mode) {
    i64_node *n = calloc(1, sizeof *n);
    if (n && !(n->name = strdup(name))) { free(n); return NULL; }
    if (n) n->mode = mode;
    return n;
}

bool i64_node_add(i64_node *f, i64_node *k) {
    if (f->kid_count == f->kid_room) {
        uint32_t room = f->kid_room ? f->kid_room * 2 : 4;
        i64_node **p = realloc(f->kids, room * sizeof *p);
        if (!p) return false;
        f->kids = p; f->kid_room = room;
    }
    f->kids[f->kid_count++] = k;
    return true;
}

static void contents_free(i64_node *n) {
    for (uint32_t i = 0; i < n->patch_count; i++) free(n->patches[i].data);
    free(n->patches); free(n->data); free(n->source); free(n->extents); free(n->packed);
    n->patches = NULL; n->data = NULL; n->source = NULL; n->extents = NULL; n->packed = NULL;
    n->patch_count = n->extent_count = 0; n->packing = 0; n->packed_size = 0; n->size = 0;
}

void i64_node_free(i64_node *n) {
    if (!n) return;
    for (uint32_t i = 0; i < n->kid_count; i++) i64_node_free(n->kids[i]);
    if (n->link && !--n->link->names) i64_node_free(n->link); // the last name of a file with several
    contents_free(n);
    free(n->name); free(n->kids); free(n);
}

static i64_node *kid(const i64_node *f, const char *name, size_t length, uint32_t *place) {
    for (uint32_t i = 0; i < f->kid_count; i++) if (!strncmp(f->kids[i]->name, name, length) && !f->kids[i]->name[length]) {
        if (place) *place = i;
        return f->kids[i];
    }
    return NULL;
}

#ifndef READABLE
#define READABLE (1ull << 30) // to read into memory
#endif

static i64_node *file_of(i64_node *n) { return n && n->link ? n->link : n; }

// The folder a path lies in, and where its last part starts
static i64_node *folder_of(i64_disk *d, const char *path, const char **last) {
    i64_node *n = d->root;
    while (n && S_ISDIR(n->mode)) {
        const char *end = strchr(path, '/');
        if (!end) { *last = path; return n; }
        if (end != path) n = kid(n, path, (size_t)(end - path), NULL);
        path = end + 1;
    }
    return NULL;
}

i64_node *i64_find(i64_disk *d, const char *path) {
    const char *last;
    i64_node *f = folder_of(d, path, &last);
    return f ? *last ? kid(f, last, strlen(last), NULL) : f : NULL;
}

static i64_node *read_image(i64_disk *d, const char *path, uint64_t offset, uint64_t length, const char **why) {
    if (d->image_count == I64_IMAGES) { *why = "there are too many images"; return NULL; }
    i64_image *image = i64_image_open(path, offset, length, why);
    i64_node *root = image ? i64_apfs_load(image, why) : NULL;
    if (root) d->images[d->image_count++] = image;
    else i64_image_close(image);
    return root;
}

i64_disk *i64_open(const char *path, uint64_t offset, uint64_t length, char *error, size_t size) {
    i64_disk *d = calloc(1, sizeof *d);
    const char *why = "out of memory";
    if (d && (d->root = read_image(d, path, offset, length, &why))) return d;
    if (error && size) snprintf(error, size, "%s", why);
    free(d);
    return NULL;
}

void i64_close(i64_disk *d) {
    if (!d) return;
    i64_node_free(d->root);
    for (int i = 0; i < d->image_count; i++) i64_image_close(d->images[i]);
    free(d);
}

const char *i64_error(const i64_disk *d) { return d->error; }

bool i64_stat(i64_disk *d, const char *path, i64_info *o) {
    i64_node *n = file_of(i64_find(d, path));
    if (!n) return i64_fail(d, "%s isn't there", path);
    *o = (i64_info){ n->uid, n->gid, n->mode, n->size, n->mtime };
    return true;
}

char *i64_list(i64_disk *d, const char *path, size_t *count) {
    i64_node *n = i64_find(d, path);
    size_t size = 1, at = 0;
    if (!n || !S_ISDIR(n->mode)) { i64_fail(d, "%s isn't a folder", path); return NULL; }
    for (uint32_t i = 0; i < n->kid_count; i++) size += strlen(n->kids[i]->name) + 1;
    char *o = malloc(size);
    if (!o) return NULL;
    for (uint32_t i = 0; i < n->kid_count; i++) { size_t k = strlen(n->kids[i]->name) + 1; memcpy(o + at, n->kids[i]->name, k); at += k; }
    *count = n->kid_count;
    return o;
}

bool i64_extents_read(i64_image *im, const i64_extent *e, uint32_t count, uint64_t at, void *to, size_t size) {
    uint8_t *o = to;
    for (uint32_t i = 0; size && i < count; i++) {
        if (at >= e[i].logical + e[i].bytes) continue;
        if (at < e[i].logical) return false;
        uint64_t in = at - e[i].logical;
        size_t n = e[i].bytes - in < size ? (size_t)(e[i].bytes - in) : size;
        if (!e[i].at) memset(o, 0, n); // a hole
        else if (!i64_image_read(im, e[i].at + in, o, n)) return false;
        o += n; at += n; size -= n;
    }
    return !size;
}

// The pieces of 64 KB in which decmpfs stores a file. Kinds: 3 and 4 zlib, 7 and 8 LZVN, 9 and 10 not
// compressed, 11 and 12 LZFSE, 13 and 14 LZBITMAP; the odd ones are in the attribute itself, the even ones in the
// resource fork.
static bool piece(int kind, const uint8_t *from, size_t size, uint8_t *to, size_t wanted) {
    if (!size) return !wanted;
    if (kind == 4 || (kind == 0 ? (from[0] & 15) == 15 : kind == 1 ? from[0] == 6 : from[0] == 0xff)) {
        if (size - 1 < wanted) return false;
        memcpy(to, from + 1, wanted);
        return true;
    }
    if (kind == 0) return i64_unpack_zlib(to, wanted, from, size) == wanted;
    uint8_t *room = malloc(65537), *framed = NULL;
    if (!room) return false;
    size_t got = 0;
    if (kind == 3) got = zbm_decompress(room, 65537, from, size, &got) ? 0 : got;
    else if (kind == 2) got = i64_unpack_lzfse(room, 65537, from, size);
    else if ((framed = malloc(size + 16))) { // an LZFSE stream with one block of LZVN
        uint32_t h[3] = { 0x6e787662, (uint32_t)wanted, (uint32_t)size };
        for (int i = 0; i < 12; i++) framed[i] = (uint8_t)(h[i / 4] >> 8 * (i % 4));
        memcpy(framed + 12, from, size); memcpy(framed + 12 + size, "bvx$", 4);
        got = i64_unpack_lzfse(room, 65537, framed, size + 16);
    }
    if (got == wanted) memcpy(to, room, wanted);
    free(framed); free(room);
    return got == wanted;
}

// What piece() shall do for this file: 0 to 4, -1 for an unknown kind
static int kind_of(const i64_node *n) {
    if (n->packing == 13 || n->packing == 14) return 3;
    if (n->packing == 9 || n->packing == 10) return 4;
    return n->packing < 3 || n->packing > 12 || ((n->packing - 3) & 3) > 1 ? -1 : (n->packing - 3) / 4;
}

uint8_t *i64_decompress(const i64_node *n) {
    int kind = kind_of(n);
    if (n->size > 1u << 30 || (n->packing != 1 && kind < 0)) return NULL;
    uint8_t *o = malloc((size_t)n->size + 1), *fork = NULL;
    size_t size = (size_t)n->size, count = (size + 65535) / 65536, length = 0;
    if (!o) return NULL;
    if (n->packing == 1) {
        if (n->packed_size - 16 < size) goto bad;
        memcpy(o, n->packed + 16, size);
        return o;
    }
    if (n->packing & 1) {
        if (!piece(kind, n->packed + 16, n->packed_size - 16, o, size)) goto bad;
        return o;
    }
    for (uint32_t i = 0; i < n->extent_count; i++) if (n->extents[i].logical + n->extents[i].bytes > length) length = (size_t)(n->extents[i].logical + n->extents[i].bytes);
    if (length < 1024 || length > (size_t)1 << 30 || !(fork = malloc(length)) || !i64_extents_read(n->image, n->extents, n->extent_count, 0, fork, length)) goto bad;
    size_t base = 0, places;
    if (n->packing == 4) {
        base = (size_t)be32(fork) + 4;
        if (base > length - 4 || le32(fork + base) != count) goto bad;
        places = base + 4;
    } else places = 0;
    size_t each = n->packing == 4 ? 8 : 4;
    if (places + (count + 1) * each > length + (n->packing == 4 ? 8 : 0)) goto bad;
    for (size_t i = 0; i < count; i++) {
        size_t at = base + le32(fork + places + each * i), k = n->packing == 4 ? le32(fork + places + 8 * i + 4) : base + le32(fork + places + 4 * i + 4) - at;
        size_t wanted = i + 1 < count ? 65536 : size - 65536 * i;
        if (at > length || k > length - at || !piece(kind, fork + at, k, o + 65536 * i, wanted)) goto bad;
    }
    free(fork);
    return o;
bad:
    free(fork); free(o);
    return NULL;
}

void *i64_read(i64_disk *d, const char *path, size_t *size) {
    i64_node *n = file_of(i64_find(d, path));
    if (!n || S_ISDIR(n->mode) || n->size > READABLE) { i64_fail(d, "%s can't be read", path); return NULL; }
    uint8_t *o = NULL;
    size_t k = (size_t)n->size;
    if (n->packing) o = i64_decompress(n);
    else if ((o = malloc(k + 1))) {
        bool ok = true;
        if (n->data) memcpy(o, n->data, k);
        else if (n->source) {
            int fd = open(n->source, O_RDONLY | O_CLOEXEC);
            size_t at = 0;
            for (ssize_t r; fd >= 0 && at < k && (r = read(fd, o + at, k - at)) > 0; ) at += (size_t)r;
            if (fd >= 0) close(fd);
            ok = at == k;
        } else ok = !k || i64_extents_read(n->image, n->extents, n->extent_count, 0, o, k);
        if (!ok) { free(o); o = NULL; }
    }
    if (!o) { i64_fail(d, "%s can't be read", path); return NULL; }
    for (uint32_t i = 0; i < n->patch_count; i++) memcpy(o + n->patches[i].at, n->patches[i].data, n->patches[i].size);
    o[k] = 0; *size = k;
    return o;
}

bool i64_make_folder(i64_disk *d, const char *path, uint32_t uid, uint32_t gid, uint16_t permissions) {
    i64_node *n = d->root;
    while (*path) {
        const char *end = strchr(path, '/');
        size_t k = end ? (size_t)(end - path) : strlen(path);
        if (k) {
            i64_node *x = kid(n, path, k, NULL);
            if (!x) {
                char name[1024];
                if (k >= sizeof name) return i64_fail(d, "a name is too long");
                memcpy(name, path, k); name[k] = 0;
                if (!(x = i64_node_new(name, S_IFDIR | permissions)) || !i64_node_add(n, x)) return i64_fail(d, "out of memory");
                x->uid = uid; x->gid = gid; x->names = 1; x->mtime = time(NULL);
            }
            if (!S_ISDIR(x->mode)) return i64_fail(d, "%s isn't a folder", path);
            n = x;
        }
        path += k + (end != NULL);
    }
    n->uid = uid; n->gid = gid; n->mode = S_IFDIR | (permissions & 07777);
    return true;
}

static i64_node *place(i64_disk *d, const char *path, uint32_t uid, uint32_t gid, uint16_t mode) {
    const char *last;
    i64_node *f = folder_of(d, path, &last);
    if (!f || !*last || (!S_ISREG(mode) && !S_ISLNK(mode))) { i64_fail(d, "%s has no folder", path); return NULL; }
    i64_node *n = kid(f, last, strlen(last), NULL);
    if (n && S_ISDIR(n->mode)) { i64_fail(d, "%s is a folder", path); return NULL; }
    if (n) i64_remove(d, path);
    if (!(n = i64_node_new(last, mode)) || !i64_node_add(f, n)) { i64_fail(d, "out of memory"); return NULL; }
    n->uid = uid; n->gid = gid; n->names = 1; n->mtime = time(NULL);
    return n;
}

bool i64_put(i64_disk *d, const char *path, const void *data, size_t size, uint32_t uid, uint32_t gid, uint16_t mode) {
    i64_node *n = place(d, path, uid, gid, mode);
    if (!n) return false;
    if (!(n->data = malloc(size + 1))) return i64_fail(d, "out of memory");
    if (size) memcpy(n->data, data, size);
    n->data[size] = 0; n->size = size;
    return true;
}

bool i64_put_file(i64_disk *d, const char *path, const char *source, uint32_t uid, uint32_t gid, uint16_t mode) {
    struct stat st;
    if (stat(source, &st) || !S_ISREG(st.st_mode)) return i64_fail(d, "%s can't be read", source);
    i64_node *n = place(d, path, uid, gid, mode);
    if (!n) return false;
    if (!(n->source = strdup(source))) return i64_fail(d, "out of memory");
    n->size = (uint64_t)st.st_size; n->mtime = st.st_mtime;
    return true;
}

bool i64_remove(i64_disk *d, const char *path) {
    const char *last;
    uint32_t at;
    i64_node *f = folder_of(d, path, &last), *n = f && *last ? kid(f, last, strlen(last), &at) : NULL;
    if (!n) return i64_fail(d, "%s isn't there", path);
    memmove(f->kids + at, f->kids + at + 1, (--f->kid_count - at) * sizeof *f->kids);
    i64_node_free(n);
    return true;
}

bool i64_patch(i64_disk *d, const char *path, uint64_t offset, const void *data, size_t size) {
    i64_node *n = file_of(i64_find(d, path));
    if (!n || !S_ISREG(n->mode) || offset > n->size || size > n->size - offset) return i64_fail(d, "%s can't be changed", path);
    struct i64_patch_ *p = realloc(n->patches, (n->patch_count + 1) * sizeof *p);
    if (!p) return i64_fail(d, "out of memory");
    n->patches = p;
    if (!(p[n->patch_count].data = malloc(size + 1))) return i64_fail(d, "out of memory");
    memcpy(p[n->patch_count].data, data, size);
    p[n->patch_count].at = offset; p[n->patch_count++].size = size;
    return true;
}

bool i64_attach(i64_disk *d, const char *path, uint64_t offset, uint64_t length, const char *at) {
    const char *last, *why = "out of memory";
    i64_node *f = folder_of(d, at, &last);
    if (!f || !*last || kid(f, last, strlen(last), NULL)) return i64_fail(d, "%s has no place", at);
    i64_node *n = read_image(d, path, offset, length, &why);
    if (!n) return i64_fail(d, "%s", why);
    free(n->name);
    if (!(n->name = strdup(last)) || !i64_node_add(f, n)) { i64_node_free(n); return i64_fail(d, "out of memory"); }
    return true;
}

void i64_consume(i64_disk *d) { d->consumes = true; }

// Gives a file one more name. Links are copied, as they have only one.
static bool name_again(i64_node *f, const char *name, i64_node *n) {
    i64_node *x = i64_node_new(name, n->mode);
    if (!x) return false;
    if (S_ISLNK(n->mode)) {
        if (n->link) n = n->link;
        x->uid = n->uid; x->gid = n->gid; x->mtime = n->mtime; x->size = n->size; x->names = 1;
        if (!(x->data = malloc((size_t)n->size + 1))) { i64_node_free(x); return false; }
        memcpy(x->data, n->data, (size_t)n->size); x->data[n->size] = 0;
        return i64_node_add(f, x);
    }
    if (!n->link) { // its first name becomes one of several
        i64_node *file = malloc(sizeof *file), first = { .name = n->name, .mode = n->mode, .link = file };
        if (!file) { i64_node_free(x); return false; }
        *file = *n; file->name = NULL; file->names = 1;
        *n = first;
    }
    if (!i64_node_add(f, x)) { i64_node_free(x); return false; }
    x->link = n->link; x->link->names++;
    return true;
}

static bool has_files(const i64_node *f) {
    for (uint32_t i = 0; i < f->kid_count; i++) if (!S_ISDIR(f->kids[i]->mode) || has_files(f->kids[i])) return true;
    return false;
}

static bool name_all(i64_node *from, i64_node *to) {
    for (uint32_t i = 0; i < from->kid_count; i++) {
        i64_node *n = from->kids[i], *there = kid(to, n->name, strlen(n->name), NULL);
        if (!S_ISDIR(n->mode)) { if (!there && !name_again(to, n->name, n)) return false; continue; }
        if (there ? !S_ISDIR(there->mode) : !has_files(n)) continue;
        if (!there) {
            if (!(there = i64_node_new(n->name, n->mode)) || !i64_node_add(to, there)) { i64_node_free(there); return false; }
            there->uid = n->uid; there->gid = n->gid; there->mtime = n->mtime; there->names = 1;
        }
        if (!name_all(n, there)) return false;
    }
    return true;
}

bool i64_name_again(i64_disk *d, const char *from, const char *to) {
    i64_node *a = i64_find(d, from), *b = i64_find(d, to);
    if (!a || !b || !S_ISDIR(a->mode) || !S_ISDIR(b->mode)) return i64_fail(d, "%s has no folder %s", from, to);
    return name_all(a, b) || i64_fail(d, "out of memory");
}

bool i64_move(i64_disk *d, const char *from, const char *to) {
    const char *last, *name;
    uint32_t at;
    i64_node *f = folder_of(d, from, &last), *n = f && *last ? kid(f, last, strlen(last), &at) : NULL, *t = folder_of(d, to, &name);
    if (!n) return i64_fail(d, "%s isn't there", from);
    size_t length = strlen(from);
    if (!strncmp(from, to, length) && (!to[length] || to[length] == '/')) return i64_fail(d, "%s can't go into itself", from);
    if (!t || !*name || kid(t, name, strlen(name), NULL)) return i64_fail(d, "%s has no place", to);
    char *renamed = strdup(name);
    if (!renamed || !i64_node_add(t, n)) { free(renamed); return i64_fail(d, "out of memory"); }
    if (t == f) for (at = 0; f->kids[at] != n; at++) {} // the first of the two
    memmove(f->kids + at, f->kids + at + 1, (--f->kid_count - at) * sizeof *f->kids);
    free(n->name); n->name = renamed;
    return true;
}
