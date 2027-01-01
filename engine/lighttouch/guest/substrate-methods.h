/* The functions of Cydia Substrate for methods, which are the same for 32-bit and 64-bit iOS: substrate.c here, and
 * ../../ios64/tweaks/substrate.c. */
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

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
