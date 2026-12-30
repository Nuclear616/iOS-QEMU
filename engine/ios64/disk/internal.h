#ifndef IOS64DISK_INTERNAL_H
#define IOS64DISK_INTERNAL_H

#ifndef _GNU_SOURCE
#define _GNU_SOURCE
#endif
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <string.h>

static inline uint16_t le16(const void *p) { const uint8_t *b = p; return (uint16_t)(b[0] | b[1] << 8); }
static inline uint32_t le32(const void *p) { const uint8_t *b = p; return b[0] | (uint32_t)b[1] << 8 | (uint32_t)b[2] << 16 | (uint32_t)b[3] << 24; }
static inline uint64_t le64(const void *p) { return le32(p) | (uint64_t)le32((const uint8_t *)p + 4) << 32; }
static inline uint32_t be32(const void *p) { const uint8_t *b = p; return (uint32_t)b[0] << 24 | (uint32_t)b[1] << 16 | (uint32_t)b[2] << 8 | b[3]; }
static inline uint64_t be64(const void *p) { return (uint64_t)be32(p) << 32 | be32((const uint8_t *)p + 4); }

// udif.c: the contents of the image's APFS partition
typedef struct i64_image i64_image;
i64_image *i64_image_open(const char *path, uint64_t offset, uint64_t length, const char **why);
bool i64_image_read(i64_image *image, uint64_t at, void *to, size_t size);
void i64_image_close(i64_image *image);
// Deletes the image's file, whose contents nobody needs any more
void i64_image_delete(i64_image *image);
// 0 when the data is damaged
size_t i64_unpack_lzfse(void *to, size_t room, const void *from, size_t size);
size_t i64_unpack_zlib(void *to, size_t room, const void *from, size_t size);

// A place of a file's contents in the partition
typedef struct { uint64_t logical, bytes, at; } i64_extent;

typedef struct i64_node i64_node;
struct i64_node {
    char *name;
    i64_node **kids; // of a folder
    uint32_t kid_count, kid_room;
    i64_node *link; // this is one of several names of that file, which has none itself
    uint32_t names; // how many names it has
    uint32_t uid, gid;
    uint16_t mode;
    int64_t mtime;
    uint64_t size;
    // where the contents are: `data`, `source`, or the extents in one of the images
    i64_image *image;
    uint8_t *data;
    char *source;
    i64_extent *extents;
    uint32_t extent_count;
    uint8_t packing; // decmpfs's kind of compression, 0: none
    uint8_t *packed; // its attribute
    size_t packed_size;
    struct i64_patch_ { uint64_t at; size_t size; uint8_t *data; } *patches;
    uint32_t patch_count;
    // for the new volume
    uint32_t id, start;
    int place; // of its image
};

enum { I64_IMAGES = 8 };
struct i64_disk {
    i64_image *images[I64_IMAGES];
    int image_count;
    bool consumes; // see i64_consume
    i64_node *root;
    char error[256];
};

// apfs.c: the folders of an image. NULL on failure, with the reason in `why`.
i64_node *i64_apfs_load(i64_image *image, const char **why);
// tree.c
i64_node *i64_node_new(const char *name, uint16_t mode);
bool i64_node_add(i64_node *folder, i64_node *kid);
void i64_node_free(i64_node *node);
i64_node *i64_find(struct i64_disk *disk, const char *path);
// Reads contents that are given as extents
bool i64_extents_read(i64_image *image, const i64_extent *extents, uint32_t count, uint64_t at, void *to, size_t size);
// The contents of a file with decmpfs's compression: free() the result
uint8_t *i64_decompress(const i64_node *node);
bool i64_fail(struct i64_disk *disk, const char *format, ...) __attribute__((format(printf, 2, 3)));

#endif
