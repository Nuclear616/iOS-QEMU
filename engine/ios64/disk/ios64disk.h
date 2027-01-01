// Turns the system image of a 64-bit iOS firmware (APFS in a compressed disk image) into a disk for the emulated
// device: one case-sensitive HFS+ volume with journal, every file in one piece.
#ifndef IOS64DISK_H
#define IOS64DISK_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct i64_disk i64_disk;
// Called now and then with what has been done so far, 0 to 1. False stops the work.
typedef bool (*i64_progress)(void *context, double fraction);

// Where a file lies in a ZIP archive. False unless it is in there without compression, as the system image in a firmware.
bool i64_stored_member(const char *archive, const char *name, uint64_t *offset, uint64_t *length);
// Writes a file from a ZIP archive to `output`. False, without such a file, when it is damaged or was stopped.
bool i64_extract_member(const char *archive, const char *name, const char *output, i64_progress progress, void *context);

// Reads the folders of the disk image that lies in `path` at `offset` (length 0: up to the end of the file).
// NULL on failure, with the reason in `error`.
i64_disk *i64_open(const char *path, uint64_t offset, uint64_t length, char *error, size_t error_size);
void i64_close(i64_disk *disk);
// Why the last call failed
const char *i64_error(const i64_disk *disk);

typedef struct {
    uint32_t uid, gid;
    uint16_t mode; // with the kind of file
    uint64_t size;
    int64_t mtime;
} i64_info;

// Adds the contents of one more disk image as the new folder `at`.
bool i64_attach(i64_disk *disk, const char *path, uint64_t offset, uint64_t length, const char *at);
// Lets i64_write delete the file of each image as soon as everything from it is on the new disk.
void i64_consume(i64_disk *disk);

// Paths are relative to the volume, without a slash at the start. Links are not followed.
bool i64_stat(i64_disk *disk, const char *path, i64_info *info);
// The names in a folder, one after another, each with a zero at its end. free() the result.
char *i64_list(i64_disk *disk, const char *path, size_t *count);
// The whole contents of a file (or where a link points). free() the result.
void *i64_read(i64_disk *disk, const char *path, size_t *size);
// Makes a folder and those above it, or changes the owner and the rights of an existing one.
bool i64_make_folder(i64_disk *disk, const char *path, uint32_t uid, uint32_t gid, uint16_t permissions);
// Adds or replaces a file. `mode` includes the kind (S_IFREG or S_IFLNK). The folder has to exist.
bool i64_put(i64_disk *disk, const char *path, const void *data, size_t size, uint32_t uid, uint32_t gid, uint16_t mode);
// The same, with the contents of a file on the host, which has to stay until i64_write has returned
bool i64_put_file(i64_disk *disk, const char *path, const char *source, uint32_t uid, uint32_t gid, uint16_t mode);
// Gives every file below the folder `from` a second name at the same place below `to`, where nothing has this name yet
bool i64_name_again(i64_disk *disk, const char *from, const char *to);
// Moves a file or a whole folder. Nothing may be there already.
bool i64_move(i64_disk *disk, const char *from, const char *to);
// Removes a file or a whole folder. False when it was not there.
bool i64_remove(i64_disk *disk, const char *path);
// Adds the files of a tar archive (ustar, packed with gzip) with their owners and rights. Folders that exist already
// stay as they are.
bool i64_unpack(i64_disk *disk, const void *archive, size_t size);
// What is inside a file packed with gzip: free() the result
void *i64_gunzip(const void *archive, size_t size, size_t *length);

// Writes other bytes into a file's contents
bool i64_patch(i64_disk *disk, const char *path, uint64_t offset, const void *data, size_t size);

// Makes changes to the shared cache of the system's libraries, and to the hashes in its signature. The list of changes
// comes from ../ios11/make-changes.py and says which version of the cache it is for.
bool i64_change_cache(i64_disk *disk, const char *path, const void *changes, size_t size);
// Makes the changes in the file of a device that is set up, whatever version of them it has. No device may use the disk. If it
// returns false, nothing was changed, or the next call goes on where this one was cut off.
bool i64_renew_cache(const char *disk, const void *changes, size_t size);

// The same for a cache in several files, all in one folder. The list is several of those lists, with the names of the files.
bool i64_change_caches(i64_disk *disk, const char *folder, const void *changes, size_t size);

// Where a section of a Mach-O file is in the file
bool i64_section(const void *file, size_t size, const char *name, size_t *offset, size_t *length);
// Calculates the hashes in a Mach-O file's signature again, after changes to the file
bool i64_sign(void *file, size_t size);
// Has a Mach-O program load one more library, if that is there when it starts. false when it has no room for the command,
// or is no such program. Call i64_sign afterwards.
bool i64_load_library(void *file, size_t size, const char *library);

typedef struct {
    uint64_t files, folders, bytes, decompressed;
} i64_result;

// Gives a name (UTF-8) in the decomposed form that HFS+ wants, as UTF-16. Needed for names outside ASCII only.
typedef size_t (*i64_decompose)(const char *name, uint16_t *out, size_t max);
// Writes the volume of `size` bytes. Where nothing is stored, the file has holes.
bool i64_write(i64_disk *disk, const char *output, uint64_t size, i64_decompose decompose, i64_progress progress,
               void *context, i64_result *result);

// Makes the volume in the file larger, unless it is already, and keeps everything on it. No device may use it. On failure, it is
// as it was. That includes one whose journal still has changes for it.
bool i64_grow(const char *path, uint64_t size, char *error, size_t error_size);

// What the kernel needs in memory at its start. `kernel` is the app's packed kernel (mkpayload.py's format), `tree`
// the app's device tree, and `apple_tree` the firmware's DeviceTree file: its description of the product goes into the
// app's tree. `files` is what the kernel shall write into the volume before iOS starts, as 0218-files-from-the-start.patch
// in ../kernel-patches describes it. Writes `image`, which belongs into memory at `*address`, and `start`, a few instructions for *entry.
bool i64_boot_files(const void *kernel, size_t kernel_size, const void *tree, size_t tree_size,
                    const void *apple_tree, size_t apple_tree_size, const char *command_line,
                    const void *files, size_t files_size, uint64_t memory,
                    const char *image, const char *start, uint64_t *address, uint64_t *entry,
                    char *error, size_t error_size);

#ifdef __cplusplus
}
#endif
#endif
