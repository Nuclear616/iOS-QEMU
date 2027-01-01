/* The functions of Cydia Substrate for iOS 7 to 9, which change no code.
 *
 * Substrate's own library writes over the code of functions, and makes code for methods. iOS takes a process for a
 * damaged one then and no longer tells anyone what it may do, which SpringBoard doesn't even start without. A jailbreak
 * changes the kernel for that. Here, a method gets another function in the tables of Objective-C, and for a function of
 * C, the pointers that the libraries have to it lead to the new one. So calls within the same library stay as they
 * are, which is less than Substrate can do. The rest of Substrate, its loader and its safe mode, is the original. */
#include <dlfcn.h>
#include <fcntl.h>
#include <mach-o/loader.h>
#include <mach-o/nlist.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <unistd.h>

typedef struct objc_class *Class;
typedef struct objc_selector *SEL;
typedef struct objc_method *Method;
typedef void (*IMP)(void);
typedef const struct mach_header *Image;

extern Method class_getInstanceMethod(Class, SEL);
extern signed char class_addMethod(Class, SEL, IMP, const char *);
extern Method *class_copyMethodList(Class, unsigned *);
extern IMP method_getImplementation(Method);
extern IMP method_setImplementation(Method, IMP);
extern const char *method_getTypeEncoding(Method);
extern SEL method_getName(Method);
extern const char *sel_getName(SEL);
extern SEL sel_registerName(const char *);

extern uint32_t _dyld_image_count(void);
extern Image _dyld_get_image_header(uint32_t);
extern const char *_dyld_get_image_name(uint32_t);
extern void _dyld_register_func_for_add_image(void (*)(Image, intptr_t));

#define EXPORT __attribute__((visibility("default")))

EXPORT char MSDebug;

/* ---- Methods --------------------------------------------------------------------------------------------- */

EXPORT void MSHookMessageEx(Class class, SEL name, IMP new, IMP *old)
{
    Method method = class && name ? class_getInstanceMethod(class, name) : 0;
    if (!method) return;
    const char *type = method_getTypeEncoding(method);
    /* Somebody may call the new one before this is done. */
    if (old) *old = method_getImplementation(method);
    /* The method can belong to a class above, which has to keep its own. */
    if (!class_addMethod(class, name, new, type)) method_setImplementation(method, new);
}

/* The old one becomes a method, with something before its name. */
EXPORT IMP MSHookMessage(Class class, SEL name, IMP new, const char *prefix)
{
    Method method = class && name ? class_getInstanceMethod(class, name) : 0;
    IMP old = 0;
    if (!method) return 0;
    if (prefix) {
        char text[512];
        if (strlen(prefix) + strlen(sel_getName(name)) < sizeof(text)) {
            strcpy(text, prefix);
            strcat(text, sel_getName(name));
            class_addMethod(class, sel_registerName(text), method_getImplementation(method), method_getTypeEncoding(method));
        }
    }
    MSHookMessageEx(class, name, new, &old);
    return old;
}

/* The methods of a class go to another one, whose own go to a third. */
EXPORT void MSHookClassPair(Class target, Class hook, Class old)
{
    unsigned count = 0;
    Method *methods = class_copyMethodList(hook, &count);
    for (unsigned i = 0; i < count; i++) {
        SEL name = method_getName(methods[i]);
        const char *type = method_getTypeEncoding(methods[i]);
        Method method = class_getInstanceMethod(target, name);
        if (method) {
            class_addMethod(old, name, method_getImplementation(method), type);
            MSHookMessageEx(target, name, method_getImplementation(methods[i]), 0);
        } else {
            class_addMethod(target, name, method_getImplementation(methods[i]), type);
        }
    }
    free(methods);
}

/* ---- Images ---------------------------------------------------------------------------------------------- */

struct parts {
    intptr_t slide;
    const struct nlist *symbols;
    const char *strings;
    const uint32_t *indirect;
    uint32_t count, strings_size;
};

static int get_parts(Image image, struct parts *parts)
{
    const struct load_command *command = (const void *)(image + 1);
    const struct symtab_command *symtab = 0;
    const struct dysymtab_command *dysymtab = 0;
    const struct segment_command *linkedit = 0;
    memset(parts, 0, sizeof(*parts));
    for (uint32_t i = 0; i < image->ncmds; i++, command = (const void *)((const char *)command + command->cmdsize)) {
        if (command->cmd == LC_SEGMENT) {
            const struct segment_command *segment = (const void *)command;
            if (!strcmp(segment->segname, "__TEXT")) parts->slide = (intptr_t)image - (intptr_t)segment->vmaddr;
            if (!strcmp(segment->segname, "__LINKEDIT")) linkedit = segment;
        } else if (command->cmd == LC_SYMTAB) {
            symtab = (const void *)command;
        } else if (command->cmd == LC_DYSYMTAB) {
            dysymtab = (const void *)command;
        }
    }
    if (!linkedit || !symtab) return 0;
    const char *base = (const char *)parts->slide + linkedit->vmaddr - linkedit->fileoff;
    parts->symbols = (const void *)(base + symtab->symoff);
    parts->count = symtab->nsyms;
    parts->strings = base + symtab->stroff;
    parts->strings_size = symtab->strsize;
    if (dysymtab && dysymtab->nindirectsyms) parts->indirect = (const void *)(base + dysymtab->indirectsymoff);
    return 1;
}

EXPORT Image MSGetImageByName(const char *file)
{
    for (uint32_t i = 0, count = _dyld_image_count(); i < count; i++) {
        const char *name = _dyld_get_image_name(i);
        if (name && file && !strcmp(name, file)) return _dyld_get_image_header(i);
    }
    return 0;
}

static void *find(const struct nlist *symbols, uint32_t count, const char *strings, uint32_t strings_size, intptr_t slide,
                  const char *name)
{
    for (uint32_t i = 0; i < count; i++) {
        const struct nlist *symbol = symbols + i;
        if ((symbol->n_type & N_STAB) || (symbol->n_type & N_TYPE) != N_SECT || (uint32_t)symbol->n_un.n_strx >= strings_size ||
            strcmp(strings + symbol->n_un.n_strx, name)) continue;
        uintptr_t address = symbol->n_value + slide;
        return (void *)(symbol->n_desc & N_ARM_THUMB_DEF ? address | 1 : address);
    }
    return 0;
}

/* iOS's libraries are together in one file, and what they don't give to others is named at its end only. */
static void *find_in_cache(Image image, intptr_t slide, const char *name)
{
    static const char *const files[] = {
        "/System/Library/Caches/com.apple.dyld/dyld_shared_cache_armv7s", "/System/Library/Caches/com.apple.dyld/dyld_shared_cache_armv7"
    };
    struct { char magic[16]; uint32_t mappings, mapping_count, images, image_count; uint64_t more[5], locals, locals_size; } header;
    struct { uint32_t symbols, symbol_count, strings, strings_size, entries, entry_count; } about;
    void *result = 0;
    for (unsigned i = 0; i < 2 && !result; i++) {
        const int file = open(files[i], O_RDONLY);
        if (file < 0) continue;
        uint64_t mapping[3];
        const off_t size = lseek(file, 0, SEEK_END);
        if (pread(file, &header, sizeof(header), 0) == sizeof(header) && header.mappings >= sizeof(header) &&
            pread(file, mapping, sizeof(mapping), header.mappings) == sizeof(mapping) && header.locals_size > sizeof(about) &&
            header.locals + header.locals_size <= (uint64_t)size && !(header.locals & 0xfff)) {
            const char *locals = mmap(0, header.locals_size, PROT_READ, MAP_PRIVATE, file, header.locals);
            if (locals != MAP_FAILED) {
                memcpy(&about, locals, sizeof(about));
                const uint32_t place = (uint32_t)((uintptr_t)image - slide - mapping[0] + mapping[2]);
                const uint32_t (*entries)[3] = (const void *)(locals + about.entries);
                for (uint32_t e = 0; e < about.entry_count; e++) {
                    if (entries[e][0] != place) continue;
                    result = find((const struct nlist *)(locals + about.symbols) + entries[e][1], entries[e][2],
                                  locals + about.strings, about.strings_size, slide, name);
                    break;
                }
                munmap((void *)locals, header.locals_size);
            }
        }
        close(file);
    }
    return result;
}

EXPORT void *MSFindSymbol(Image image, const char *name)
{
    struct parts parts;
    void *result = 0;
    if (!name) return 0;
    if (!image) {
        for (uint32_t i = 0, count = _dyld_image_count(); i < count && !result; i++) {
            if (get_parts(_dyld_get_image_header(i), &parts)) {
                result = find(parts.symbols, parts.count, parts.strings, parts.strings_size, parts.slide, name);
            }
        }
        return result;
    }
    if (!get_parts(image, &parts)) return 0;
    result = find(parts.symbols, parts.count, parts.strings, parts.strings_size, parts.slide, name);
    /* In the shared cache */
    if (!result && (image->flags & 0x80000000u)) result = find_in_cache(image, parts.slide, name);
    return result;
}

/* ---- Functions of C -------------------------------------------------------------------------------------- */

static struct hook { const void *old, *new; const char *name; } hooks[512];
static unsigned hook_count;

/* Leads the pointers of an image to others, from the hook with the number first on. */
static void lead(Image image, unsigned first)
{
    struct parts parts;
    if (!image || image->magic != MH_MAGIC || !get_parts(image, &parts)) return;
    const struct load_command *command = (const void *)(image + 1);
    for (uint32_t i = 0; i < image->ncmds; i++, command = (const void *)((const char *)command + command->cmdsize)) {
        const struct segment_command *segment = (const void *)command;
        if (command->cmd != LC_SEGMENT || !(segment->initprot & VM_PROT_WRITE)) continue;
        const struct section *section = (const void *)(segment + 1);
        for (uint32_t s = 0; s < segment->nsects; s++, section++) {
            const uint32_t type = section->flags & SECTION_TYPE;
            if (type != S_NON_LAZY_SYMBOL_POINTERS && type != S_LAZY_SYMBOL_POINTERS) continue;
            const void **pointers = (const void **)(parts.slide + section->addr);
            for (uint32_t p = 0; p < section->size / sizeof(void *); p++) {
                const void *value = pointers[p];
                for (unsigned h = first; h < hook_count; h++) {
                    int fits = value == hooks[h].old;
                    /* One that nobody has called yet leads to dyld, which would look for the name. */
                    if (!fits && type == S_LAZY_SYMBOL_POINTERS && hooks[h].name && parts.indirect && value != hooks[h].new &&
                        !(image->flags & 0x80000000u)) {
                        const uint32_t symbol = parts.indirect[section->reserved1 + p];
                        fits = !(symbol & (INDIRECT_SYMBOL_LOCAL | INDIRECT_SYMBOL_ABS)) && symbol < parts.count &&
                               (parts.symbols[symbol].n_type & N_TYPE) == N_UNDF &&
                               !strcmp(parts.strings + parts.symbols[symbol].n_un.n_strx, hooks[h].name);
                    }
                    if (fits) {
                        pointers[p] = value = hooks[h].new;
                    }
                }
            }
        }
    }
}

static void added(Image image, intptr_t slide)
{
    (void)slide;
    lead(image, 0);
}

EXPORT void MSHookFunction(void *function, void *new, void **old)
{
    if (!function || !new) return;
    if (old) *old = function;
    if (hook_count == sizeof(hooks) / sizeof(*hooks)) return;
    Dl_info info;
    const char *name = 0;
    if (dladdr(function, &info) && info.dli_sname && ((uintptr_t)info.dli_saddr & ~1u) == ((uintptr_t)function & ~1u)) {
        /* Symbols have a line before the name. */
        char *text = malloc(strlen(info.dli_sname) + 2);
        if (text) {
            text[0] = '_';
            strcpy(text + 1, info.dli_sname);
        }
        name = text;
    }
    const unsigned number = hook_count;
    hooks[number] = (struct hook){function, new, name};
    hook_count++;
    if (!number) {
        /* This goes through all that are there, and comes again for each new one. */
        _dyld_register_func_for_add_image(added);
    } else {
        for (uint32_t i = 0, count = _dyld_image_count(); i < count; i++) lead(_dyld_get_image_header(i), number);
    }
}

/* ---- What tweaks in C++ call ----------------------------------------------------------------------------- */

EXPORT IMP hook_message(Class class, SEL name, IMP new, const char *prefix)
    __asm__("__Z13MSHookMessageP10objc_classP13objc_selectorPFP11objc_objectS4_S2_zEPKc");
IMP hook_message(Class class, SEL name, IMP new, const char *prefix) { return MSHookMessage(class, name, new, prefix); }

EXPORT void hook_function(void *function, void *new, void **old) __asm__("__Z14MSHookFunctionPvS_PS_");
void hook_function(void *function, void *new, void **old) { MSHookFunction(function, new, old); }
