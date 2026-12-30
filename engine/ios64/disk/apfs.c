// Reads the tree of folders of an APFS volume, after Apple's "Apple File System Reference".
#include "internal.h"

#include <stdlib.h>
#include <sys/stat.h>

enum { MAX_BLOCK = 65536, MAX_DEPTH = 12 };

typedef struct { uint64_t oid, xid, at; } mapping;
typedef struct { uint64_t id, parent, xid; uint32_t kind; } name_entry;
typedef struct { uint64_t id; i64_node *node; uint64_t stream; } inode;
typedef struct { uint64_t parent, id; char *name; } entry;
typedef struct { uint64_t id; i64_extent extent; } extent;
typedef struct { uint64_t id, stream, size; uint8_t *data; bool fork; } attribute;

typedef struct {
    i64_image *im;
    uint32_t block;
    uint64_t blocks;
    mapping *map; size_t map_count, map_room;
    inode *inodes; size_t inode_count, inode_room;
    entry *entries; size_t entry_count, entry_room;
    extent *extents; size_t extent_count, extent_room;
    attribute *attributes; size_t attribute_count, attribute_room;
    bool hashed, sealed;
    uint64_t first_child; // in a sealed volume, children are counted from here
    const char *why;
    uint64_t visited;
} volume;

static bool grow(void **p, size_t count, size_t *room, size_t each) {
    if (count < *room) return true;
    size_t n = *room ? *room * 2 : 1024;
    void *q = realloc(*p, n * each);
    if (!q) return false;
    *p = q; *room = n;
    return true;
}
#define GROW(v, list, one) grow((void **)&(v)->list, (v)->one##_count, &(v)->one##_room, sizeof *(v)->list)

static bool sum_ok(const uint8_t *b, uint32_t size) {
    uint64_t a = 0, c = 0;
    for (uint32_t i = 8; i < size; i += 4) { a = (a + le32(b + i)) % 0xffffffff; c = (c + a) % 0xffffffff; }
    uint64_t lo = 0xffffffff - (a + c) % 0xffffffff, hi = 0xffffffff - (a + lo) % 0xffffffff;
    return le64(b) == (hi << 32 | lo);
}

static bool block(volume *v, uint64_t at, uint8_t *to) {
    if (at >= v->blocks || !i64_image_read(v->im, at * v->block, to, v->block)) { v->why = "a block of the volume can't be read"; return false; }
    // The nodes of a sealed volume's trees have no header with a sum: whoever refers to them has their hash.
    if (!sum_ok(to, v->block) && !(v->sealed && le16(to + 32) & 0x10)) { v->why = "a block of the volume is damaged"; return false; }
    return true;
}

typedef bool (*record)(volume *v, const uint8_t *key, uint32_t key_size, const uint8_t *value, uint32_t value_size);

static uint64_t resolve(const volume *v, uint64_t oid) {
    size_t lo = 0, hi = v->map_count;
    while (lo < hi) { size_t mid = (lo + hi) / 2; if (v->map[mid].oid <= oid) lo = mid + 1; else hi = mid; }
    return lo && v->map[lo - 1].oid == oid ? v->map[lo - 1].at : UINT64_MAX;
}

// Every record of a B-tree, in order. With `is_virtual`, children are named by object numbers.
static bool walk(volume *v, uint64_t at, bool is_virtual, int depth, uint32_t fixed_key, uint32_t fixed_value, record f) {
    if (depth > MAX_DEPTH || ++v->visited > v->blocks) { v->why = "a tree of the volume is damaged"; return false; }
    uint8_t *b = malloc(v->block);
    if (!b) { v->why = "out of memory"; return false; }
    bool ok = block(v, at, b);
    if (!ok) { free(b); return false; }
    uint32_t flags = le16(b + 32), level = le16(b + 34), n = le32(b + 36), toc = 56u + le16(b + 40), keys = toc + le16(b + 42);
    uint32_t end = v->block - (flags & 1 ? 40 : 0), each = flags & 4 ? 4 : 8;
    v->why = "a tree of the volume is damaged";
    if (keys > end || n > (keys - toc) / each || (level == 0) != !!(flags & 2)) ok = false;
    for (uint32_t i = 0; ok && i < n; i++) {
        const uint8_t *t = b + toc + each * i;
        uint32_t k, ks, d, ds;
        if (flags & 4) { k = le16(t); d = le16(t + 2); ks = fixed_key; ds = level ? 8 : fixed_value; }
        else { k = le16(t); ks = le16(t + 2); d = le16(t + 4); ds = le16(t + 6); }
        if (level == 0 && d == 0xffff) { d = ds = 0; }
        if (keys + k + ks > end || d > end || ds > d || end - d < keys) { ok = false; break; }
        const uint8_t *key = b + keys + k, *value = b + end - d;
        if (level) {
            if (ds < 8) { ok = false; break; }
            uint64_t child = le64(value);
            if (is_virtual) child = resolve(v, v->first_child + child);
            ok = walk(v, child, is_virtual, depth + 1, fixed_key, fixed_value, f);
        } else ok = f(v, key, ks, value, ds);
    }
    free(b);
    return ok;
}

static bool map_record(volume *v, const uint8_t *key, uint32_t ks, const uint8_t *value, uint32_t vs) {
    if (ks < 16 || vs < 16) return false;
    mapping m = { le64(key), le64(key + 8), le64(value + 8) };
    if (le32(value) & 1) return true; // deleted
    if (v->map_count && v->map[v->map_count - 1].oid == m.oid) { v->map[v->map_count - 1] = m; return true; } // a later state
    if (!grow((void **)&v->map, v->map_count, &v->map_room, sizeof m)) return false;
    v->map[v->map_count++] = m;
    return true;
}

static bool load_map(volume *v, uint64_t at) {
    uint8_t *b = malloc(v->block);
    bool ok = b && block(v, at, b);
    uint64_t tree = ok ? le64(b + 48) : 0;
    free(b);
    v->map_count = 0;
    return ok && walk(v, tree, false, 0, 16, 16, map_record);
}

static bool file_record(volume *v, const uint8_t *key, uint32_t ks, const uint8_t *value, uint32_t vs) {
    if (ks < 8) return false;
    uint64_t id = le64(key) & 0x0fffffffffffffff;
    switch (key[7] >> 4) {
    case 3: { // a file or a folder
        if (vs < 92 || !GROW(v, inodes, inode)) return false;
        i64_node *n = i64_node_new("", le16(value + 80));
        if (!n) return false;
        v->inodes[v->inode_count++] = (inode){ id, n, le64(value + 8) };
        n->mtime = (int64_t)(le64(value + 24) / 1000000000); n->uid = le32(value + 72); n->gid = le32(value + 76);
        if (vs >= 96) {
            uint32_t count = le16(value + 92), at = 96 + 4 * count;
            if (at > vs) return false;
            for (uint32_t i = 0; i < count; i++) {
                const uint8_t *x = value + 96 + 4 * i;
                uint32_t size = le16(x + 2);
                if (size > vs - at) return false;
                if (x[0] == 8 && size >= 8) n->size = le64(value + at);
                at += (size + 7) & ~7u;
                if (at > vs) { if (i + 1 < count) return false; at = vs; }
            }
        }
        return true;
    }
    case 4: { // an attribute
        if (ks < 10 || vs < 4) return false;
        const char *name = (const char *)key + 10;
        uint32_t length = le16(key + 8), flags = le16(value), size = le16(value + 2);
        if (length > ks - 10 || size > vs - 4) return false;
        bool fork = length == 23 && !memcmp(name, "com.apple.ResourceFork", 23), packed = length == 18 && !memcmp(name, "com.apple.decmpfs", 18);
        bool link = length == 21 && !memcmp(name, "com.apple.fs.symlink", 21);
        if (!fork && !packed && !link) return true;
        if (!GROW(v, attributes, attribute)) return false;
        attribute a = { id, 0, size, NULL, fork };
        if (flags & 1) { if (size < 16) return false; a.stream = le64(value + 4); a.size = le64(value + 12); }
        else { if (!(a.data = malloc(size + 1u))) return false; memcpy(a.data, value + 4, size); a.data[size] = 0; }
        v->attributes[v->attribute_count++] = a;
        return true;
    }
    case 8: { // a piece of a file's contents
        if (ks < 16 || vs < 16 || !GROW(v, extents, extent)) return false;
        v->extents[v->extent_count++] = (extent){ id, { le64(key + 8), le64(value) & 0x00ffffffffffffff, le64(value + 8) * v->block } };
        return true;
    }
    case 9: { // a name in a folder
        uint32_t head = v->hashed ? 12 : 10;
        if (ks < head || vs < 18 || !GROW(v, entries, entry)) return false;
        uint32_t length = v->hashed ? le32(key + 8) & 0x3ff : le16(key + 8);
        if (!length || length > ks - head || key[head + length - 1]) return false;
        char *name = strdup((const char *)key + head);
        if (!name) return false;
        v->entries[v->entry_count++] = (entry){ id, le64(value), name };
        return true;
    }
    default: return true;
    }
}

// The records of a tree come sorted by their object, so everything can be found by halving.
#define FIND(list, count, wanted, field) \
    size_t lo = 0, hi = (count); while (lo < hi) { size_t mid = (lo + hi) / 2; if ((list)[mid].field < (wanted)) lo = mid + 1; else hi = mid; }

static inode *find_inode(volume *v, uint64_t id) {
    FIND(v->inodes, v->inode_count, id, id)
    return lo < v->inode_count && v->inodes[lo].id == id ? &v->inodes[lo] : NULL;
}

static bool give_extents(volume *v, i64_node *n, uint64_t stream) {
    FIND(v->extents, v->extent_count, stream, id)
    size_t end = lo;
    while (end < v->extent_count && v->extents[end].id == stream) end++;
    free(n->extents);
    n->extents = NULL; n->extent_count = 0;
    if (end == lo) return true;
    if (!(n->extents = malloc((end - lo) * sizeof *n->extents))) return false;
    for (size_t i = lo; i < end; i++) n->extents[n->extent_count++] = v->extents[i].extent;
    return true;
}

// A large attribute lies outside of the tree.
static bool read_stream(volume *v, attribute *a) {
    i64_node n = { 0 };
    bool ok = a->size <= 64 << 20 && give_extents(v, &n, a->stream) && (a->data = calloc(1, (size_t)a->size + 1)) &&
              i64_extents_read(v->im, n.extents, n.extent_count, 0, a->data, (size_t)a->size);
    free(n.extents);
    return ok;
}

static bool give_contents(volume *v, inode *i) {
    i64_node *n = i->node;
    attribute *fork = NULL;
    bool packed = false;
    FIND(v->attributes, v->attribute_count, i->id, id)
    for (; lo < v->attribute_count && v->attributes[lo].id == i->id; lo++) {
        attribute *a = &v->attributes[lo];
        if (a->fork) { fork = a; continue; }
        if (!a->data && !read_stream(v, a)) { v->why = "a file's attribute can't be read"; return false; }
        if (S_ISLNK(n->mode)) { n->data = a->data; a->data = NULL; n->size = strlen((char *)n->data); return true; }
        if (S_ISREG(n->mode) && a->size >= 16 && le32(a->data) == 0x636d7066) {
            packed = true; n->packing = (uint8_t)le32(a->data + 4); n->size = le64(a->data + 8);
            n->packed = a->data; n->packed_size = (size_t)a->size; a->data = NULL;
        }
    }
    if (S_ISLNK(n->mode)) { v->why = "a link points nowhere"; return false; }
    if (!S_ISREG(n->mode)) return true;
    if (!packed) return !n->size || give_extents(v, n, i->stream);
    if (n->packing & 1) return true; // the contents are in the attribute
    if (!fork) { v->why = "a compressed file has no contents"; return false; }
    if (fork->data) { v->why = "a compressed file is stored in an unknown way"; return false; }
    return give_extents(v, n, fork->stream);
}

// A piece of a file's contents in a sealed volume, which has a tree for these alone
static bool piece_record(volume *v, const uint8_t *key, uint32_t ks, const uint8_t *value, uint32_t vs) {
    if (ks < 16 || vs < 16 || !GROW(v, extents, extent)) return false;
    v->extents[v->extent_count++] = (extent){ le64(key), { le64(key + 8), le64(value) & 0x00ffffffffffffff, le64(value + 8) * v->block } };
    return true;
}

static bool load(volume *v, i64_node **root) {
    uint8_t *b = malloc(MAX_BLOCK), *best = NULL;
    uint64_t newest = 0, tree, map;
    if (!b) return false;
    v->why = "the image has no APFS container";
    if (!i64_image_read(v->im, 0, b, 4096) || memcmp(b + 32, "NXSB", 4)) goto bad;
    v->block = le32(b + 36); v->blocks = le64(b + 40);
    if (v->block < 4096 || v->block > MAX_BLOCK || v->block & (v->block - 1) || v->blocks > UINT64_MAX / MAX_BLOCK) goto bad;
    uint32_t area = le32(b + 104); uint64_t first = le64(b + 112);
    if (area > 65536 || !(best = malloc(v->block))) goto bad;
    for (uint32_t i = 0; i < area; i++) { // the newest state
        if (!i64_image_read(v->im, (first + i) * v->block, b, v->block)) goto bad;
        if (memcmp(b + 32, "NXSB", 4) || !sum_ok(b, v->block) || le64(b + 16) < newest) continue;
        newest = le64(b + 16); memcpy(best, b, v->block);
    }
    if (!newest || !load_map(v, le64(best + 160))) goto bad;
    if (le64(best + 192)) { v->why = "the image has more than one volume"; goto bad; }
    if (!block(v, resolve(v, le64(best + 184)), b)) goto bad;
    v->why = "the image has no APFS volume";
    if (memcmp(b + 32, "APSB", 4)) goto bad;
    v->hashed = le64(b + 56) & 9;
    map = le64(b + 128); tree = le64(b + 136);
    if (!load_map(v, map)) goto bad;
    uint64_t pieces = le64(b + 1032);
    v->sealed = le64(b + 56) & 0x20;
    v->first_child = v->sealed ? tree : 0;
    if (!walk(v, resolve(v, tree), true, 0, 0, 0, file_record)) goto bad;
    if (v->sealed && !walk(v, pieces, false, 0, 16, 16, piece_record)) goto bad;
    for (size_t i = 0; i < v->inode_count; i++) if (!give_contents(v, &v->inodes[i])) goto bad;
    inode *top = find_inode(v, 2);
    v->why = "the volume has no folders";
    if (!top || !S_ISDIR(top->node->mode)) goto bad;
    top->node->names = 1; *root = top->node;
    v->why = "a folder of the volume is damaged";
    for (size_t i = 0; i < v->entry_count; i++) {
        inode *in = find_inode(v, v->entries[i].id);
        if (v->entries[i].parent == 1) continue; // the volume's own folders
        if (!in) goto bad;
        in->node->names++;
    }
    for (size_t i = 0; i < v->entry_count; i++) {
        entry *e = &v->entries[i];
        inode *in = find_inode(v, e->id), *up = find_inode(v, e->parent);
        if (e->parent == 1) continue;
        if (!up || !S_ISDIR(up->node->mode)) goto bad;
        i64_node *n = in->node;
        if (n->names > 1) { // every name of such a file is a link, and the file has none itself
            if (S_ISDIR(n->mode) || !(n = i64_node_new(e->name, in->node->mode))) goto bad;
            n->link = in->node;
        } else { free(n->name); n->name = e->name; e->name = NULL; }
        if (!i64_node_add(up->node, n)) goto bad;
    }
    free(b); free(best);
    return true;
bad:
    free(b); free(best);
    return false;
}

i64_node *i64_apfs_load(i64_image *image, const char **why) {
    volume v = { .im = image, .why = "out of memory" };
    i64_node *root = NULL;
    bool ok = load(&v, &root);
    if (!ok) { *why = v.why; root = NULL; }
    for (size_t i = 0; i < v.inode_count; i++) v.inodes[i].node->image = image;
    // what has got no name isn't in the tree; after a failure nothing is
    for (size_t i = 0; i < v.inode_count; i++) if (!ok || !v.inodes[i].node->names) {
        if (!ok) v.inodes[i].node->kid_count = 0;
        i64_node_free(v.inodes[i].node);
    }
    for (size_t i = 0; i < v.entry_count; i++) free(v.entries[i].name);
    for (size_t i = 0; i < v.attribute_count; i++) free(v.attributes[i].data);
    free(v.map); free(v.inodes); free(v.entries); free(v.extents); free(v.attributes);
    return root;
}
