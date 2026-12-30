// Writes the tree as a case-sensitive HFS+ volume with journal, after Apple's technical note 1150: every file lies in
// one piece, and the catalog is made in one go from its sorted records.
#include "internal.h"
#include "ios64disk.h"

#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

enum { BS = 4096, NODE = 8192, JOURNAL = 8 << 20, PART = 1 << 20 };
static const uint32_t EPOCH = 2082844800; // from 1904 to 1970

typedef struct { uint8_t *b; size_t n; } out;
static void p8(out *o, uint8_t v) { o->b[o->n++] = v; }
static void p16(out *o, uint32_t v) { p8(o, (uint8_t)(v >> 8)); p8(o, (uint8_t)v); }
static void p32(out *o, uint32_t v) { p16(o, v >> 16); p16(o, v & 0xffff); }
static void p64(out *o, uint64_t v) { p32(o, (uint32_t)(v >> 32)); p32(o, (uint32_t)v); }
static void zero(out *o, size_t n) { memset(o->b + o->n, 0, n); o->n += n; }
static void bytes(out *o, const void *p, size_t n) { memcpy(o->b + o->n, p, n); o->n += n; }

typedef struct {
    uint32_t parent;
    uint16_t name_size, size; // in bytes
    uint8_t *data; // the name (UTF-16, big end first), then the record
} rec;

typedef struct {
    i64_disk *d;
    int fd;
    uint32_t now, next, files, folders;
    uint64_t pos, total;
    rec *recs; size_t count, room;
    i64_node **order; size_t order_count, order_room;
    i64_node *priv;
    i64_decompose decompose;
} writer;

static bool put(int fd, const void *from, size_t size, uint64_t at) {
    for (const uint8_t *p = from; size;) {
        ssize_t n = pwrite(fd, p, size, (off_t)at);
        if (n <= 0) return false;
        p += n; at += (uint64_t)n; size -= (size_t)n;
    }
    return true;
}

static bool numbers(writer *w, i64_node *n) {
    for (uint32_t i = 0; i < n->kid_count; i++) {
        i64_node *k = n->kids[i];
        k->id = w->next++;
        if (k->link && !k->link->id) {
            char name[32];
            k->link->id = w->next++;
            snprintf(name, sizeof name, "iNode%u", k->link->id);
            free(k->link->name);
            if (!(k->link->name = strdup(name)) || !i64_node_add(w->priv, k->link)) return false;
        }
        if (S_ISDIR(k->mode) && k != w->priv && !numbers(w, k)) return false;
    }
    return true;
}

static bool contents(writer *w, i64_node *n) {
    for (uint32_t i = 0; i < n->kid_count; i++) {
        i64_node *k = n->kids[i];
        if (S_ISDIR(k->mode)) { if (!contents(w, k)) return false; continue; }
        if (k->link || k->start || !k->size) continue;
        if (w->order_count == w->order_room) {
            size_t room = w->order_room ? w->order_room * 2 : 4096;
            i64_node **p = realloc(w->order, room * sizeof *p);
            if (!p) return false;
            w->order = p; w->order_room = room;
        }
        for (k->place = 0; k->place < w->d->image_count && w->d->images[k->place] != k->image; ) k->place++;
        w->order[w->order_count++] = k;
    }
    return true;
}

// The files go in the order in which the image has them: it is unpacked from the start to the end once.
static uint64_t origin(const i64_node *n) { return n->extent_count ? n->extents[0].at : UINT64_MAX; }
static int by_origin(const void *a, const void *b) {
    const i64_node *x = *(i64_node *const *)a, *y = *(i64_node *const *)b;
    if (x->extent_count && y->extent_count && x->place != y->place) return x->place < y->place ? -1 : 1;
    uint64_t p = origin(x), q = origin(y);
    return p != q ? p < q ? -1 : 1 : x->id < y->id ? -1 : x->id > y->id;
}

static bool name_of(writer *w, const char *s, out *o) {
    uint16_t u[256];
    size_t n = 0;
    const uint8_t *p = (const uint8_t *)s;
    while (*p && *p < 0x80 && n < 256) u[n++] = *p++;
    if (*p) {
        n = w->decompose ? w->decompose(s, u, 256) : 0;
        if (!n) return i64_fail(w->d, "the name %s can't be written", s);
    }
    if (n > 255) return i64_fail(w->d, "the name %s is too long", s);
    for (size_t i = 0; i < n; i++) p16(o, u[i] == ':' ? '/' : u[i]);
    return true;
}

static void fork_of(out *o, uint64_t size, uint32_t start) {
    uint32_t n = (uint32_t)((size + BS - 1) / BS);
    p64(o, size); p32(o, 0); p32(o, n); p32(o, n ? start : 0); p32(o, n); zero(o, 56);
}

static bool add(writer *w, uint32_t parent, const uint8_t *name, size_t name_size, const out *r) {
    if (w->count == w->room) {
        size_t room = w->room ? w->room * 2 : 65536;
        rec *p = realloc(w->recs, room * sizeof *p);
        if (!p) return i64_fail(w->d, "out of memory");
        w->recs = p; w->room = room;
    }
    uint8_t *data = malloc(name_size + r->n);
    if (!data) return i64_fail(w->d, "out of memory");
    memcpy(data, name, name_size); memcpy(data + name_size, r->b, r->n);
    w->recs[w->count++] = (rec){ parent, (uint16_t)name_size, (uint16_t)r->n, data };
    return true;
}

static bool records(writer *w, i64_node *n, uint32_t parent) {
    uint8_t name_room[512], room[1024];
    out name = { name_room, 0 }, o = { room, 0 };
    if (!name_of(w, n->name, &name)) return false;
    uint32_t d = n->mtime > 0 ? (uint32_t)n->mtime + EPOCH : w->now;
    bool folder = S_ISDIR(n->mode), hidden = n == w->priv;
    bool own = !strcmp(n->name, ".journal") || !strcmp(n->name, ".journal_info_block");
    if (folder) {
        uint32_t subs = 0;
        for (uint32_t i = 0; i < n->kid_count; i++) subs += S_ISDIR(n->kids[i]->mode);
        w->folders++;
        p16(&o, 1); p16(&o, 0x10); p32(&o, n->kid_count); p32(&o, n->id);
        p32(&o, hidden ? w->now : d); p32(&o, d); p32(&o, d); p32(&o, d); p32(&o, 0);
        p32(&o, n->uid); p32(&o, n->gid); p8(&o, 0); p8(&o, 0); p16(&o, n->mode); p32(&o, 0);
        if (hidden) { zero(&o, 8); p16(&o, 0x5000); p16(&o, 22460); p16(&o, 22460); p16(&o, 0); } else zero(&o, 16);
        zero(&o, 16); p32(&o, 0); p32(&o, subs);
    } else {
        i64_node *l = n->link;
        w->files++;
        p16(&o, 2); p16(&o, 2); p32(&o, 0); p32(&o, n->id);
        p32(&o, l ? w->now : d); p32(&o, d); p32(&o, d); p32(&o, d); p32(&o, 0);
        p32(&o, l ? 0 : n->uid); p32(&o, l ? 0 : n->gid); p8(&o, 0); p8(&o, 0); p16(&o, l ? 0100444 : n->mode);
        p32(&o, l ? l->id : n->names > 1 ? n->names : 0);
        if (l) { bytes(&o, "hlnkhfs+", 8); zero(&o, 8); }
        else if (S_ISLNK(n->mode)) { bytes(&o, "slnkrhap", 8); zero(&o, 8); }
        else if (own && parent == 2) { zero(&o, 8); p16(&o, 0x5000); zero(&o, 6); }
        else zero(&o, 16);
        zero(&o, 16); p32(&o, 0); p32(&o, 0);
        fork_of(&o, l ? 0 : n->size, n->start); zero(&o, 80);
    }
    if (!add(w, parent, name.b, name.n, &o)) return false;
    o.n = 0;
    p16(&o, folder ? 3 : 4); p16(&o, 0); p32(&o, parent); p16(&o, (uint32_t)name.n / 2); bytes(&o, name.b, name.n);
    if (!add(w, n->id, NULL, 0, &o)) return false;
    for (uint32_t i = 0; folder && i < n->kid_count; i++) if (!records(w, n->kids[i], n->id)) return false;
    return true;
}

static int by_key(const void *a, const void *b) {
    const rec *x = a, *y = b;
    if (x->parent != y->parent) return x->parent < y->parent ? -1 : 1;
    int c = memcmp(x->data, y->data, x->name_size < y->name_size ? x->name_size : y->name_size);
    return c ? c : (int)x->name_size - (int)y->name_size;
}

typedef struct { uint8_t *b; uint32_t used, total, node; } tree;

static void header(tree *t, uint32_t levels, uint32_t root, uint32_t records_, uint32_t first, uint32_t last, uint32_t key, uint32_t attributes, uint8_t compare) {
    out o = { t->b, 0 };
    p32(&o, 0); p32(&o, 0); p8(&o, 1); p8(&o, 0); p16(&o, 3); p16(&o, 0);
    p16(&o, levels); p32(&o, root); p32(&o, records_); p32(&o, first); p32(&o, last); p16(&o, t->node); p16(&o, key);
    p32(&o, t->total); p32(&o, t->total - t->used); p16(&o, 0); p32(&o, t->node * 64); p8(&o, 0); p8(&o, compare); p32(&o, attributes);
    for (uint32_t i = 0; i < t->used; i++) t->b[248 + i / 8] |= 0x80 >> i % 8;
    o.n = t->node - 8; p16(&o, t->node - 8); p16(&o, 248); p16(&o, 120); p16(&o, 14);
}

static bool empty_tree(tree *t, uint32_t node, uint32_t spare, uint32_t key, uint32_t attributes) {
    *t = (tree){ calloc(1, node), 1, 1 + spare, node };
    if (t->b) header(t, 0, 0, 0, 0, 0, key, attributes, 0);
    return t->b;
}

typedef struct { const uint8_t *key; uint32_t child; } branch;

// Puts records into nodes of one level. `at` is where the next record goes, and `n` how many the node has.
static void close_node(uint8_t *b, uint32_t at, uint32_t n) { b[NODE - 2 * (n + 1)] = (uint8_t)(at >> 8); b[NODE - 2 * (n + 1) + 1] = (uint8_t)at; }

static bool catalog(writer *w, tree *t, uint32_t spare) {
    uint64_t size = 0;
    for (size_t i = 0; i < w->count; i++) size += 10u + w->recs[i].name_size + w->recs[i].size;
    size_t most = (size_t)(size / (NODE - 1200)) + 64, up_count = 0; // records are below 1200 bytes, so no node stays emptier
    most += most / 6 + 8;
    *t = (tree){ calloc(most, NODE), 1, 0, NODE };
    branch *up = malloc(most * sizeof *up);
    uint32_t levels = 0, root = 0, last = 0;
    bool ok = t->b && up;
    while (ok && (!levels || up_count > 1)) {
        size_t n = levels ? up_count : w->count, made = 0;
        uint32_t begin = t->used, at = 0, in = 0;
        uint8_t *b = NULL;
        for (size_t i = 0; i < n; i++) {
            const uint8_t *key = NULL;
            uint32_t ks, ds, child = levels ? up[i].child : 0;
            if (levels) { key = up[i].key; ks = 2u + ((uint32_t)key[0] << 8 | key[1]); ds = 4; }
            else { ks = 8u + w->recs[i].name_size; ds = w->recs[i].size; }
            if (!b || at + ks + ds + 2 * (in + 2) > NODE) {
                if (b) close_node(b, at, in);
                if (t->used == most) { ok = false; break; }
                b = t->b + (size_t)t->used * NODE;
                up[made].child = t->used++; up[made++].key = b + 14;
                b[8] = levels ? 0 : 0xff; b[9] = (uint8_t)(levels + 1);
                at = 14; in = 0;
            }
            b[NODE - 2 * (in + 1)] = (uint8_t)(at >> 8); b[NODE - 2 * (in + 1) + 1] = (uint8_t)at;
            out o = { b, at };
            if (levels) { bytes(&o, key, ks); p32(&o, child); }
            else {
                rec *r = &w->recs[i];
                p16(&o, 6u + r->name_size); p32(&o, r->parent); p16(&o, r->name_size / 2u); bytes(&o, r->data, (size_t)r->name_size + r->size);
            }
            at = (uint32_t)o.n; in++;
            b[10] = (uint8_t)(in >> 8); b[11] = (uint8_t)in;
        }
        if (!ok) break;
        close_node(b, at, in);
        for (uint32_t i = begin; i < t->used; i++) {
            out o = { t->b + (size_t)i * NODE, 0 };
            p32(&o, i + 1 < t->used ? i + 1 : 0); p32(&o, i > begin ? i - 1 : 0);
        }
        if (!levels) last = t->used - 1;
        levels++; up_count = made; root = t->used - 1;
    }
    free(up);
    t->total = t->used + spare;
    if (!ok || t->total > (NODE - 256) * 8) return i64_fail(w->d, "the volume has too many files");
    header(t, levels, root, (uint32_t)w->count, 1, last, 516, 6, 0xbc);
    return true;
}

// Writes what isn't zero
static bool pour(int fd, const uint8_t *b, size_t size, uint64_t at) {
    static const uint8_t nothing[BS];
    for (size_t i = 0; i < size;) {
        size_t n = size - i < BS ? size - i : BS;
        if (!memcmp(b + i, nothing, n)) { i += n; continue; }
        size_t j = i + n;
        while (j < size) { n = size - j < BS ? size - j : BS; if (!memcmp(b + j, nothing, n)) break; j += n; }
        if (!put(fd, b + i, j - i, at + i)) return false;
        i = j;
    }
    return true;
}

static bool copy(writer *w, i64_node *n, uint8_t *part, i64_result *r) {
    uint64_t to = (uint64_t)n->start * BS;
    bool ok = true;
    int fd = -1;
    if (n->data) ok = pour(w->fd, n->data, (size_t)n->size, to);
    else if (n->packing) {
        uint8_t *b = i64_decompress(n);
        if (!b) return i64_fail(w->d, "%s can't be unpacked (%d)", n->name, n->packing);
        ok = pour(w->fd, b, (size_t)n->size, to);
        free(b); r->decompressed++;
    } else {
        if (n->source && (fd = open(n->source, O_RDONLY | O_CLOEXEC)) < 0) return i64_fail(w->d, "%s can't be read", n->source);
        for (uint64_t at = 0; ok && at < n->size; at += PART) {
            size_t k = n->size - at < PART ? (size_t)(n->size - at) : PART;
            if (fd >= 0) {
                size_t have = 0;
                for (ssize_t g; have < k && (g = pread(fd, part + have, k - have, (off_t)(at + have))) > 0; ) have += (size_t)g;
                if (have < k) { close(fd); return i64_fail(w->d, "%s has changed", n->source); }
            } else if (!i64_extents_read(n->image, n->extents, n->extent_count, at, part, k)) return i64_fail(w->d, "%s is damaged", n->name);
            ok = pour(w->fd, part, k, to + at);
        }
        if (fd >= 0) close(fd);
    }
    for (uint32_t i = 0; ok && i < n->patch_count; i++) ok = put(w->fd, n->patches[i].data, n->patches[i].size, to + n->patches[i].at);
    return ok || i64_fail(w->d, "the new disk can't be written: %s", strerror(errno));
}

static bool write_volume(writer *w, uint64_t size, i64_progress progress, void *context, i64_result *result) {
    i64_disk *d = w->d;
    i64_node *root = d->root, *jib = i64_node_new(".journal_info_block", S_IFREG), *journal = i64_node_new(".journal", S_IFREG);
    uint8_t *part = malloc(PART), *map = NULL;
    tree cat = { 0 }, ext = { 0 }, att = { 0 };
    bool ok = false;
    uint64_t all = 0, done = 0;
    double told = 0;
    if (!(w->priv = i64_node_new("HFS+ Private Data", S_IFDIR)) || !jib || !journal || !part) { i64_fail(d, "out of memory"); goto end; }
    if (!i64_node_add(root, w->priv) || !i64_node_add(root, jib) || !i64_node_add(root, journal)) goto end;
    jib->size = BS; journal->size = JOURNAL; jib->names = journal->names = w->priv->names = 1;
    w->total = size / BS; w->next = 16; root->id = 2;
    if (w->total < 1024 || w->total > UINT32_MAX) { i64_fail(d, "the volume can't have this size"); goto end; }
    // The space: header, map, journal, then the files and the trees
    uint64_t map_blocks = (w->total + BS * 8 - 1) / (BS * 8);
    jib->start = (uint32_t)(1 + map_blocks); journal->start = jib->start + 1;
    w->pos = journal->start + JOURNAL / BS;
    if (!numbers(w, root) || !contents(w, root)) { i64_fail(d, "out of memory"); goto end; }
    qsort(w->order, w->order_count, sizeof *w->order, by_origin);
    for (size_t i = 0; i < w->order_count; i++) {
        i64_node *n = w->order[i];
        all += n->size;
        if (n->size > size || w->pos + (n->size + BS - 1) / BS >= w->total) { i64_fail(d, "the files don't fit on the disk"); goto end; }
        n->start = (uint32_t)w->pos; w->pos += (n->size + BS - 1) / BS;
    }
    if (!records(w, root, 1)) goto end;
    // four zeros are at the start of the hidden folder's name, where a C string would end
    for (size_t i = 0; i < w->count; i++) {
        static const uint8_t PRIVATE[] = { 0,'H',0,'F',0,'S',0,'+',0,' ',0,'P',0,'r',0,'i',0,'v',0,'a',0,'t',0,'e',0,' ',0,'D',0,'a',0,'t',0,'a' };
        rec *r = &w->recs[i];
        bool folder = r->parent == 2 && r->name_size == sizeof PRIVATE && !memcmp(r->data, PRIVATE, sizeof PRIVATE);
        bool thread = r->parent == w->priv->id && !r->name_size;
        if (!folder && !thread) continue;
        uint8_t *b = calloc(1, (size_t)r->name_size + r->size + 8);
        if (!b) { i64_fail(d, "out of memory"); goto end; }
        if (folder) { memcpy(b + 8, r->data, (size_t)r->name_size + r->size); r->name_size += 8; }
        else { memcpy(b, r->data, 8); b[9] = (uint8_t)(r->size / 2 - 5 + 4); memcpy(b + 18, r->data + 10, r->size - 10u); r->size += 8; }
        free(r->data); r->data = b;
    }
    qsort(w->recs, w->count, sizeof *w->recs, by_key);
    for (size_t i = 1; i < w->count; i++) if (!by_key(&w->recs[i - 1], &w->recs[i])) { i64_fail(d, "two files have the same name"); goto end; }
    if (!catalog(w, &cat, 12000)) goto end;
    if (!empty_tree(&ext, 4096, 255, 10, 2) || !empty_tree(&att, 8192, 511, 266, 6)) { i64_fail(d, "out of memory"); goto end; }
    tree *trees[] = { &ext, &att, &cat };
    uint32_t starts[3];
    for (int i = 0; i < 3; i++) { starts[i] = (uint32_t)w->pos; w->pos += (uint64_t)trees[i]->total * trees[i]->node / BS; }
    if (w->pos >= w->total - 16) { i64_fail(d, "the files don't fit on the disk"); goto end; }
    if (ftruncate(w->fd, (off_t)size)) { i64_fail(d, "the new disk can't be written: %s", strerror(errno)); goto end; }
    for (size_t i = 0; i < w->order_count; i++) {
        i64_node *n = w->order[i], *next = i + 1 < w->order_count ? w->order[i + 1] : NULL;
        if (!copy(w, n, part, result)) goto end;
        if (d->consumes && n->extent_count && (!next || !next->extent_count || next->image != n->image)) i64_image_delete(n->image);
        done += n->size;
        double f = all ? (double)done / (double)all : 1;
        if (progress && f - told >= 0.002) { told = f; if (!progress(context, f)) { i64_fail(d, "stopped"); goto end; } }
    }
    if (!(map = calloc(map_blocks, BS))) { i64_fail(d, "out of memory"); goto end; }
    memset(map, 0xff, w->pos / 8);
    for (uint64_t i = w->pos & ~7ull; i < w->pos; i++) map[i / 8] |= 0x80 >> i % 8;
    map[(w->total - 1) / 8] |= 0x80 >> (w->total - 1) % 8;
    bool written = put(w->fd, map, map_blocks * BS, BS);
    for (int i = 0; i < 3; i++) written &= put(w->fd, trees[i]->b, (size_t)trees[i]->used * trees[i]->node, (uint64_t)starts[i] * BS);
    uint8_t room[512] = { 0 };
    out o = { room, 0 };
    p32(&o, 5); zero(&o, 32); p64(&o, (uint64_t)journal->start * BS); p64(&o, JOURNAL);
    written &= put(w->fd, room, o.n, (uint64_t)jib->start * BS);
    o.n = 0;
    p16(&o, 0x4858); p16(&o, 5); p32(&o, 1 << 8 | 1 << 13); bytes(&o, "HFSJ", 4); p32(&o, jib->start);
    p32(&o, w->now); p32(&o, w->now); p32(&o, 0); p32(&o, w->now); p32(&o, w->files); p32(&o, w->folders - 1);
    p32(&o, BS); p32(&o, (uint32_t)w->total); p32(&o, (uint32_t)(w->total - w->pos - 1)); p32(&o, (uint32_t)w->pos);
    p32(&o, 65536); p32(&o, 65536); p32(&o, w->next); p32(&o, 1); p64(&o, 1); zero(&o, 24);
    uint8_t unique[8] = { 0 };
    int random = open("/dev/urandom", O_RDONLY | O_CLOEXEC);
    if (random >= 0) { if (read(random, unique, 8) != 8) unique[0] = 1; close(random); }
    bytes(&o, unique, 8);
    struct { uint64_t bytes; uint32_t at; } forks[] = {
        { map_blocks * BS, 1 }, { (uint64_t)ext.total * ext.node, starts[0] },
        { (uint64_t)cat.total * cat.node, starts[2] }, { (uint64_t)att.total * att.node, starts[1] },
    };
    for (int i = 0; i < 4; i++) {
        uint32_t n = (uint32_t)(forks[i].bytes / BS);
        p64(&o, forks[i].bytes); p32(&o, (uint32_t)forks[i].bytes); p32(&o, n); p32(&o, forks[i].at); p32(&o, n); zero(&o, 56);
    }
    zero(&o, 80);
    written &= put(w->fd, room, 512, 1024) && put(w->fd, room, 512, size - 1024);
    if (!written) { i64_fail(d, "the new disk can't be written: %s", strerror(errno)); goto end; }
    result->files = w->files; result->folders = w->folders - 1; result->bytes = w->pos * BS;
    if (progress) progress(context, 1);
    ok = true;
end:
    free(map); free(part); free(cat.b); free(ext.b); free(att.b);
    return ok;
}

bool i64_write(i64_disk *d, const char *output, uint64_t size, i64_decompose decompose, i64_progress progress, void *context, i64_result *result) {
    i64_result own = { 0 };
    writer w = { .d = d, .decompose = decompose, .now = (uint32_t)time(NULL) + EPOCH };
    if (!d->root->id) d->root->mtime = d->root->mtime ? d->root->mtime : time(NULL);
    else return i64_fail(d, "the tree has already been written");
    free(d->root->name);
    d->root->name = strdup("iOSRoot");
    w.fd = open(output, O_RDWR | O_CREAT | O_TRUNC | O_CLOEXEC, 0644);
    bool ok = w.fd >= 0 && d->root->name ? write_volume(&w, size, progress, context, &own) : i64_fail(d, "%s can't be made: %s", output, strerror(errno));
    if (w.fd >= 0) close(w.fd);
    for (size_t i = 0; i < w.count; i++) free(w.recs[i].data);
    // the files with several names aren't owned by the hidden folder
    if (w.priv) for (; w.priv->kid_count;) w.priv->kid_count--;
    free(w.recs); free(w.order);
    if (result) *result = own;
    return ok;
}
