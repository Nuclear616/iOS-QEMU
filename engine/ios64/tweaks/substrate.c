/* The functions of Cydia Substrate for 64-bit iOS 11, for the loader and the safe mode of ElleKit.
 *
 * ElleKit's own library is in Swift, which iOS has since 12.2. This one is in C and needs nothing else. It writes a jump over
 * the start of a function, and puts the instructions that were there in a place of their own. */
#include <dlfcn.h>
#include <fcntl.h>
#include <libkern/OSCacheControl.h>
#include <mach-o/loader.h>
#include <mach-o/nlist.h>
#include <mach/mach.h>
#include <pthread.h>
#include <sys/mman.h>
#include <unistd.h>
#include "../../lighttouch/guest/substrate-methods.h"

/* ---- Images ---------------------------------------------------------------------------------------------- */

EXPORT Image MSGetImageByName(const char *file)
{
    for (uint32_t i = 0, count = _dyld_image_count(); i < count; i++) {
        const char *name = _dyld_get_image_name(i);
        if (name && file && !strcmp(name, file)) return _dyld_get_image_header(i);
    }
    return 0;
}

EXPORT void MSCloseImage(Image image) { (void)image; }

static void *find(const struct nlist_64 *symbols, uint32_t count, const char *strings, uint32_t strings_size, intptr_t slide,
                  const char *name)
{
    for (uint32_t i = 0; i < count; i++) {
        const struct nlist_64 *symbol = symbols + i;
        if (!(symbol->n_type & N_STAB) && (symbol->n_type & N_TYPE) == N_SECT && symbol->n_un.n_strx < strings_size &&
            !strcmp(strings + symbol->n_un.n_strx, name)) return (void *)(symbol->n_value + slide);
    }
    return 0;
}

/* iOS's libraries are together in one file, and what they don't give to others is named at its end only. */
static void *find_in_cache(Image image, intptr_t slide, const char *name)
{
    struct { char magic[16]; uint32_t mappings, mapping_count, images, image_count; uint64_t more[5], locals, locals_size; } header;
    struct { uint32_t symbols, symbol_count, strings, strings_size, entries, entry_count; } about;
    uint64_t mapping[3];
    void *result = 0;
    const int file = open("/System/Library/Caches/com.apple.dyld/dyld_shared_cache_arm64", O_RDONLY);
    if (file < 0) return 0;
    const off_t size = lseek(file, 0, SEEK_END);
    if (pread(file, &header, sizeof(header), 0) == sizeof(header) && header.mappings >= sizeof(header) &&
        pread(file, mapping, sizeof(mapping), header.mappings) == sizeof(mapping) && header.locals_size > sizeof(about) &&
        header.locals + header.locals_size <= (uint64_t)size && !(header.locals & (vm_page_size - 1))) {
        const char *locals = mmap(0, header.locals_size, PROT_READ, MAP_PRIVATE, file, (off_t)header.locals);
        if (locals != MAP_FAILED) {
            memcpy(&about, locals, sizeof(about));
            const uint64_t place = (uint64_t)image - slide - mapping[0] + mapping[2];
            const uint32_t (*entries)[3] = (const void *)(locals + about.entries);
            for (uint32_t e = 0; e < about.entry_count; e++) {
                if (entries[e][0] != place) continue;
                result = find((const struct nlist_64 *)(locals + about.symbols) + entries[e][1], entries[e][2],
                              locals + about.strings, about.strings_size, slide, name);
                break;
            }
            munmap((void *)locals, header.locals_size);
        }
    }
    close(file);
    return result;
}

static void *find_in_image(Image image, const char *name, int in_cache)
{
    const struct load_command *command = (const void *)((const struct mach_header_64 *)image + 1);
    const struct symtab_command *symtab = 0;
    const struct segment_command_64 *linkedit = 0;
    intptr_t slide = 0;
    if (image->magic != MH_MAGIC_64) return 0;
    for (uint32_t i = 0; i < image->ncmds; i++, command = (const void *)((const char *)command + command->cmdsize)) {
        const struct segment_command_64 *segment = (const void *)command;
        if (command->cmd == LC_SYMTAB) symtab = (const void *)command;
        if (command->cmd != LC_SEGMENT_64) continue;
        if (!strcmp(segment->segname, "__TEXT")) slide = (intptr_t)image - (intptr_t)segment->vmaddr;
        if (!strcmp(segment->segname, "__LINKEDIT")) linkedit = segment;
    }
    if (!linkedit || !symtab) return 0;
    const char *base = (const char *)slide + linkedit->vmaddr - linkedit->fileoff;
    void *result = find((const void *)(base + symtab->symoff), symtab->nsyms, base + symtab->stroff, symtab->strsize, slide, name);
    return !result && in_cache && (image->flags & 0x80000000u) ? find_in_cache(image, slide, name) : result;
}

EXPORT void *MSFindSymbol(Image image, const char *name)
{
    void *result = 0;
    if (!name) return 0;
    if (image) return find_in_image(image, name, 1);
    for (uint32_t i = 0, count = _dyld_image_count(); i < count && !result; i++) {
        result = find_in_image(_dyld_get_image_header(i), name, 0);
    }
    return result;
}

/* ---- Functions of C -------------------------------------------------------------------------------------- */

static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;

/* What a process may do with its memory at an address, 0 where there is none */
static vm_prot_t rights_of(vm_address_t address)
{
    vm_address_t region = address;
    vm_size_t size = 0;
    natural_t depth = 8; /* iOS's own libraries are in a map within the map. */
    vm_region_submap_short_info_data_64_t info;
    mach_msg_type_number_t count = VM_REGION_SUBMAP_SHORT_INFO_COUNT_64;
    if (vm_region_recurse_64(mach_task_self(), &region, &size, &depth, (vm_region_recurse_info_t)&info, &count)) return 0;
    return region <= address ? info.protection : 0;
}

/* Changes memory that may be code. The page is never without its right to run, as others may be in it at this moment. */
EXPORT void MSHookMemory(void *target, const void *data, size_t size)
{
    const vm_address_t page = vm_page_size, begin = (vm_address_t)target & ~(page - 1);
    const vm_size_t all = (((vm_address_t)target + size + page - 1) & ~(page - 1)) - begin;
    const vm_prot_t rights = rights_of(begin);
    vm_address_t copy = 0, place = begin;
    vm_prot_t current, maximum;
    if (!size || !rights) return;
    if (rights & VM_PROT_WRITE) {
        memcpy(target, data, size);
        return;
    }
    if (vm_allocate(mach_task_self(), &copy, all, VM_FLAGS_ANYWHERE)) return;
    memcpy((void *)copy, (const void *)begin, all);
    memcpy((char *)copy + ((vm_address_t)target - begin), data, size);
    sys_dcache_flush((void *)copy, all);
    if (!vm_protect(mach_task_self(), copy, all, 0, rights) &&
        !vm_remap(mach_task_self(), &place, all, 0, VM_FLAGS_FIXED | VM_FLAGS_OVERWRITE, mach_task_self(), copy, 0, &current,
                  &maximum, VM_INHERIT_COPY)) {
        sys_icache_invalidate((void *)begin, all);
    }
    vm_deallocate(mach_task_self(), copy, all);
}

/* x16 and x17 are free between functions. */
enum { LDR_X16_8 = 0x58000050, LDR_X17_8 = 0x58000051, BR_X16 = 0xD61F0200, BR_X17 = 0xD61F0220, BLR_X17 = 0xD63F0220 };

/* ldr register, of the eight bytes after the branch over them */
static uint32_t *load(uint32_t *out, unsigned reg, uint64_t value)
{
    *out++ = 0x58000040 | reg;
    *out++ = 0x14000003;
    memcpy(out, &value, 8);
    return out + 2;
}

static uint32_t *jump(uint32_t *out, uint64_t target)
{
    *out++ = LDR_X17_8;
    *out++ = BR_X17;
    memcpy(out, &target, 8);
    return out + 2;
}

static int64_t offset(uint32_t code, unsigned from, unsigned bits)
{
    return (int64_t)((uint64_t)code << (64 - from - bits)) >> (64 - bits) << 2;
}

/* Writes what does the same as an instruction at another place, or nothing if it can't. inside is the end of what is replaced. */
static uint32_t *moved(uint32_t *out, uint32_t code, uint64_t at, uint64_t function, uint64_t inside)
{
    const unsigned reg = code & 31;
    uint64_t target;
    if ((code & 0x1F000000) == 0x10000000) { /* adr, adrp */
        const int64_t value = offset(code, 5, 19) | (code >> 29 & 3);
        return load(out, reg, code >> 31 ? (at & ~0xFFFull) + ((uint64_t)value << 12) : at + value);
    }
    if ((code & 0x7C000000) == 0x14000000) { /* b, bl */
        target = at + offset(code, 0, 26);
        if (target >= function && target < inside) return 0;
        if (!(code >> 31)) return jump(out, target);
        out = load(out, 17, target);
        *out++ = BLR_X17;
        return out;
    }
    if ((code & 0xFF000000) == 0x54000000 || (code & 0x7C000000) == 0x34000000) { /* b.cond, cbz, cbnz, tbz, tbnz */
        const int is_test = (code & 0x7E000000) == 0x36000000;
        target = at + (is_test ? offset(code, 5, 14) : offset(code, 5, 19));
        if (target >= function && target < inside) return 0;
        *out++ = (code & ~(is_test ? 0x3FFFu << 5 : 0x7FFFFu << 5)) | 2 << 5;
        *out++ = 0x14000005;
        return jump(out, target);
    }
    if ((code & 0x3B000000) == 0x18000000) { /* ldr and others of a value near it */
        target = at + offset(code, 5, 19);
        if (target < inside && target + 16 > function) return 0;
        const unsigned size = code >> 30;
        if (code >> 26 & 1) { /* of x17 to s, d or q */
            out = load(out, 17, target);
            *out++ = (size == 0 ? 0xBD400220 : size == 1 ? 0xFD400220 : 0x3DC00220) | reg;
        } else if (size < 3) { /* not for prfm */
            out = load(out, reg, target);
            *out++ = (size == 0 ? 0xB9400000 : size == 1 ? 0xF9400000 : 0xB9800000) | reg << 5 | reg;
        }
        return out;
    }
    *out++ = code;
    return out;
}

/* Whether nothing after it belongs to it: ret, br, b */
static int is_end(uint32_t code) { return (code & 0xFFBFFC1F) == 0xD61F0000 || (code & 0xFC000000) == 0x14000000; }

/* A page of memory near enough for adrp, for the jump of a short function */
static uint32_t *near_page(uint64_t function)
{
    for (uint64_t step = 1; step < 0xF0; step++) {
        for (int side = 0; side < 2; side++) {
            vm_address_t place = ((side ? function - (step << 24) : function + (step << 24)) & ~(uint64_t)(vm_page_size - 1));
            if (!vm_allocate(mach_task_self(), &place, vm_page_size, VM_FLAGS_FIXED)) return (void *)place;
        }
    }
    return 0;
}

static int make_code(void *place, size_t size)
{
    sys_dcache_flush(place, size);
    if (vm_protect(mach_task_self(), (vm_address_t)place, size, 0, VM_PROT_READ | VM_PROT_EXECUTE)) return 0;
    sys_icache_invalidate(place, size);
    return 1;
}

/* Where a jump of this library leads to, if the code is one */
static uint64_t *jump_at(const uint32_t *code)
{
    if (code[0] == LDR_X16_8 && code[1] == BR_X16) return (uint64_t *)(code + 2);
    if ((code[0] & 0x9F00001F) == 0x90000010 && code[1] == BR_X16) {
        const uint64_t value = (uint64_t)(offset(code[0], 5, 19) | (code[0] >> 29 & 3)) << 12;
        const uint32_t *page = (const void *)(((uint64_t)code & ~0xFFFull) + value);
        if (rights_of((vm_address_t)page) & VM_PROT_READ && page[0] == LDR_X16_8 && page[1] == BR_X16) return (uint64_t *)(page + 2);
    }
    return 0;
}

static uint32_t *room, *room_end;

static int hook(uint32_t *function, void *new, void **old)
{
    uint64_t *known = jump_at(function);
    if (known) { /* The one before gets what this one leaves. */
        if (old) *old = (void *)*known;
        MSHookMemory(known, &new, 8);
        return 1;
    }
    unsigned count = 0, is_done = 0;
    while (count < 4 && !is_done) is_done = is_end(function[count++]);
    if (count < 2) return 0;
    uint32_t *page = 0;
    if (count < 4) {
        count = 2;
        is_done = is_end(function[1]);
        if (!(page = near_page((uint64_t)function))) return 0;
    }

    /* The instructions that go, and the way back. At most 5 words for each, and 4 for the way. */
    enum { WORDS = 32 };
    if (room == room_end) {
        vm_address_t place = 0;
        if (vm_allocate(mach_task_self(), &place, vm_page_size, VM_FLAGS_ANYWHERE)) return 0;
        room = (uint32_t *)place;
        room_end = room + vm_page_size / 4;
        if (!make_code(room, vm_page_size)) return 0;
    }
    uint32_t words[WORDS] = {0}, *out = words;
    for (unsigned i = 0; i < count; i++) {
        /* What loads an address of its own has it in the next words, wherever those are. */
        out = moved(out, function[i], (uint64_t)(function + i), (uint64_t)function, (uint64_t)(function + count));
        if (!out) return 0;
    }
    if (!is_done) jump(out, (uint64_t)(function + count));
    MSHookMemory(room, words, sizeof(words));
    if (memcmp(room, words, sizeof(words))) return 0;
    if (old) *old = room;
    room += WORDS;

    uint32_t start[4] = {LDR_X16_8, BR_X16};
    memcpy(start + 2, &new, 8);
    if (page) {
        memcpy(page, start, sizeof(start));
        if (!make_code(page, vm_page_size)) return 0;
        const int64_t pages = (int64_t)((uint64_t)page >> 12) - (int64_t)((uint64_t)function >> 12);
        start[0] = 0x90000010 | (uint32_t)(pages & 3) << 29 | (uint32_t)(pages >> 2 & 0x7FFFF) << 5;
    }
    MSHookMemory(function, start, count * 4);
    return 1;
}

EXPORT void MSHookFunction(void *function, void *new, void **old)
{
    if (old) *old = function;
    if (!function || !new) return;
    pthread_mutex_lock(&lock);
    hook(function, new, old);
    pthread_mutex_unlock(&lock);
}

/* ---- What tweaks in C++ call ----------------------------------------------------------------------------- */

EXPORT IMP hook_message(Class class, SEL name, IMP new, const char *prefix)
    __asm__("__Z13MSHookMessageP10objc_classP13objc_selectorPFP11objc_objectS4_S2_zEPKc");
IMP hook_message(Class class, SEL name, IMP new, const char *prefix) { return MSHookMessage(class, name, new, prefix); }

EXPORT void hook_function(void *function, void *new, void **old) __asm__("__Z14MSHookFunctionPvS_PS_");
void hook_function(void *function, void *new, void **old) { MSHookFunction(function, new, old); }
