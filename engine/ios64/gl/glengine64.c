/*
 * The GL plug-in ("GLEngine") for a 64-bit iOS that is run on the virt machine with -device virt-gles.
 *
 * OpenGLES.framework of iOS 11 loads GLEngine.bundle, asks it for a context and a table of GL functions, and from
 * then on every gl* call jumps through that table with the context the plug-in made as its first argument. The code
 * here is that plug-in: it hands the calls to QEMU's OpenGL ES bridge (hw/arm/gles-host.c), which draws with the GL
 * of the machine QEMU runs on. It is the 64-bit counterpart of opengles.c, with Apple's EAGL left in place.
 *
 * iOS 11 refuses to load a file that isn't in its shared cache, so this code is put over the cache's own copy of the
 * plug-in, which only works with Apple's GPU (glengine64.py). That is why it is one position independent piece without
 * relocations: no initialised data, no tables of pointers, and the system's functions are reached by distance
 * (glengine64-stubs.s). Its variables live in the plug-in's own zeroed ones (struct globals).
 */
#ifndef IOS
#define IOS 11
#endif
typedef unsigned char u8;
typedef unsigned int u32;
typedef int i32;
typedef unsigned long u64;
typedef long i64;
#define NULL ((void *)0)
#define INLINE static inline __attribute__((always_inline))

/* The bridge's own operations (include/hw/arm/guest-services/gles.h) */
enum {
    OP_PRESENT = 0x1000, OP_PRESENT_SURFACE, OP_LOG, OP_BIND_SURFACE, OP_NEW_SHAREGROUP, OP_DELETE_SHAREGROUP,
    OP_NEW_CONTEXT, OP_DELETE_CONTEXT, OP_DRAWABLE_STORAGE, OP_BATCH, OP_CAPABILITIES, OP_SET_ERROR,
};
enum { CAP_FRAMEBUFFER_FETCH = 1, CAP_MAP_BUFFER = 2 };
#define BATCH_WORDS 4096
#define FOURCC_BGRA 0x42475241u

/* glengine64-stubs.s: the trap (x0 = operation | arguments << 32, x1 = context, x2... = arguments) and the system */
i64 trap6(u64 op, u64 ctx, u64 a0, u64 a1, u64 a2, u64 a3, u64 a4, u64 a5);
i64 trap12(u64 op, u64 ctx, u64 a0, u64 a1, u64 a2, u64 a3, u64 a4, u64 a5, u64 a6, u64 a7, u64 a8, u64 a9, u64 a10,
           u64 a11);
struct globals *globals(void);
void *calloc(u64 n, u64 size);
void free(void *p);
void os_unfair_lock_lock(u32 *l);
void os_unfair_lock_unlock(u32 *l);
void CFRelease(const void *o);
const char *getprogname(void);
void *IOSurfaceLookup(u32 id);
u32 IOSurfaceGetID(void *s);
i32 IOSurfaceLock(void *s, u32 options, u32 *seed);
i32 IOSurfaceUnlock(void *s, u32 options, u32 *seed);
void *IOSurfaceGetBaseAddress(void *s);
u64 IOSurfaceGetBytesPerRow(void *s);
u64 IOSurfaceGetBytesPerElement(void *s);
u64 IOSurfaceGetWidth(void *s);
u64 IOSurfaceGetHeight(void *s);
u32 IOSurfaceGetPixelFormat(void *s);
u64 IOSurfaceGetPlaneCount(void *s);
void *IOSurfaceGetBaseAddressOfPlane(void *s, u64 plane);
u64 IOSurfaceGetBytesPerRowOfPlane(void *s, u64 plane);
u64 IOSurfaceGetWidthOfPlane(void *s, u64 plane);
u64 IOSurfaceGetHeightOfPlane(void *s, u64 plane);

/* A texture that shows an IOSurface keeps it, as the GPU's driver does: the host reads and writes its pages later. */
typedef struct held { struct held *next; u32 name; void *surface; } held_t;
typedef struct map { struct map *next; u32 name; u64 size; void *data; } map_t;
/* What the contexts of one EAGLSharegroup have in common */
typedef struct group { struct group *next; void *shared; u32 host, users; held_t *held; map_t *maps; } group_t;
struct pixel_format { struct pixel_format *next; u32 renderer, flags; u64 rest[6]; };
struct globals {
    u32 lock, said, missing;
    group_t *groups;
    struct pixel_format format;
};

#define UNITS 32
typedef struct gc {
    u32 host, queued;                   /* the host's context; words in the queue */
    u32 *queue;                         /* calls that need no answer: [number | arguments << 16, arguments...] */
    u32 api, caps, unit;
    u32 bound[UNITS];                   /* GL_TEXTURE_2D's texture in each unit */
    group_t *group;
    /* A CAEAGLLayer: its window, and the buffer the next frame goes to */
    void **window;
    void *buffer;
    u32 width, height, begun;
} GC;

/* ------------------------------------------------------------------------------------------------- calls --- */

static __attribute__((noinline)) void flush(GC *g)
{
    u32 n = g->queued;

    g->queued = 0;
    trap6(OP_BATCH | 2ul << 32, g->host, (u64)g->queue, n, 0, 0, 0, 0);
}

static __attribute__((noinline)) i64 T6(u64 op, GC *g, u64 a0, u64 a1, u64 a2, u64 a3, u64 a4, u64 a5)
{
    if (g->queued) flush(g);
    return trap6(op, g->host, a0, a1, a2, a3, a4, a5);
}

static __attribute__((noinline)) i64 T12(u64 op, GC *g, u64 a0, u64 a1, u64 a2, u64 a3, u64 a4, u64 a5, u64 a6, u64 a7,
                                         u64 a8, u64 a9, u64 a10, u64 a11)
{
    if (g->queued) flush(g);
    return trap12(op, g->host, a0, a1, a2, a3, a4, a5, a6, a7, a8, a9, a10, a11);
}

/* Room for a call with n arguments in the queue; the number is already filled in */
INLINE u32 *Q(GC *g, u32 id, u32 n)
{
    u32 *q;

    if (__builtin_expect(g->queued + 1 + n > BATCH_WORDS, 0)) flush(g);
    q = g->queue + g->queued;
    g->queued += 1 + n;
    q[0] = id | n << 16;
    return q + 1;
}

INLINE u32 F(float f) { union { float f; u32 u; } x; x.f = f; return x.u; }
INLINE i64 P(i64 r) { return r < 0 ? 0 : r; }           /* -1 from the host: refused */

static u64 length(const char *s) { u64 n = 0; while (s[n]) n++; return n; }
static void say(const char *s) { trap6(OP_LOG | 2ul << 32, 0, (u64)s, length(s), 0, 0, 0, 0); }

/* A function the bridge doesn't have: said a few times a program, and an error for the program */
static __attribute__((noinline)) i64 missing(GC *g, const char *name)
{
    struct globals *G = globals();

    if (G->missing < 40) {
        G->missing++;
        say("[gles] no "); say(name); say("\n");
    }
    T6(OP_SET_ERROR | 1ul << 32, g, 0x0502 /* GL_INVALID_OPERATION */, 0, 0, 0, 0, 0);
    return 0;
}

#include "glengine64-table.h"

/* ---------------------------------------------------------------------------------- calls done by hand --- */

#define GL_TEXTURE_2D 0x0DE1

static void h_glActiveTexture(GC *g, u32 unit)
{
    g->unit = unit - 0x84C0;
    Q(g, ID_glActiveTexture, 1)[0] = unit;
}

static void h_glBindTexture(GC *g, u32 target, u32 name)
{
    u32 *q = Q(g, ID_glBindTexture, 2);

    q[0] = target;
    q[1] = name;
    if (target == GL_TEXTURE_2D && g->unit < UNITS) g->bound[g->unit] = name;
}

/* The surface a texture shows from now on (NULL: none) */
static void hold(GC *g, u32 name, void *surface)
{
    struct globals *G = globals();
    held_t *h, **p;
    void *old = NULL;

    os_unfair_lock_lock(&G->lock);
    for (p = &g->group->held; (h = *p) && h->name != name; p = &h->next) { }
    if (h) {
        old = h->surface;
        h->surface = surface;
        if (!surface) { *p = h->next; free(h); }
    } else if (surface && (h = calloc(1, sizeof(*h)))) {
        h->name = name; h->surface = surface; h->next = g->group->held; g->group->held = h;
    }
    os_unfair_lock_unlock(&G->lock);
    if (old) CFRelease(old);
}

static void h_glDeleteTextures(GC *g, i32 n, const u32 *names)
{
    i32 i;
    u32 k;

    T6(ID_glDeleteTextures | 2ul << 32, g, (u32)n, (u64)names, 0, 0, 0, 0);
    for (i = 0; names && i < n; i++) {
        if (!names[i]) continue;
        if (g->group->held) hold(g, names[i], NULL);
        for (k = 0; k < UNITS; k++) if (g->bound[k] == names[i]) g->bound[k] = 0;
    }
}

/* Implementation limits: the host's own can be larger than any iPhone's, and programs size things by them. */
INLINE i32 limit(u32 pname)
{
    switch (pname) {
    case 0x0D33: case 0x84E8: case 0x851C: case 0x0D3A: return 4096;   /* texture, renderbuffer, cube map, viewport */
    case 0x8869: return 16;                                            /* MAX_VERTEX_ATTRIBS */
    case 0x8DFB: return 512;                                           /* MAX_VERTEX_UNIFORM_VECTORS */
    case 0x8DFC: return 15;                                            /* MAX_VARYING_VECTORS */
    case 0x8DFD: return 224;                                           /* MAX_FRAGMENT_UNIFORM_VECTORS */
    case 0x8872: return 16;                                            /* MAX_TEXTURE_IMAGE_UNITS */
    case 0x8B4C: return 16;                                            /* MAX_VERTEX_TEXTURE_IMAGE_UNITS */
    case 0x8B4D: return 32;                                            /* MAX_COMBINED_TEXTURE_IMAGE_UNITS */
    default: return 0;
    }
}

static void h_glGetIntegerv(GC *g, u32 pname, i32 *v)
{
    i32 m = limit(pname);

    T6(ID_glGetIntegerv | 2ul << 32, g, pname, (u64)v, 0, 0, 0, 0);
    if (m && v && v[0] > m) v[0] = m;
    if (pname == 0x0D3A && v && v[1] > m) v[1] = m;
}

static void h_glGetFloatv(GC *g, u32 pname, float *v)
{
    i32 m = limit(pname);

    T6(ID_glGetFloatv | 2ul << 32, g, pname, (u64)v, 0, 0, 0, 0);
    if (m && v && v[0] > (float)m) v[0] = (float)m;
    if (pname == 0x0D3A && v && v[1] > (float)m) v[1] = (float)m;
}

#define EXT_1 "GL_OES_mapbuffer GL_EXT_map_buffer_range GL_APPLE_texture_2D_limited_npot GL_APPLE_texture_format_BGRA8888 " \
    "GL_APPLE_texture_max_level GL_EXT_blend_minmax GL_EXT_discard_framebuffer GL_EXT_read_format_bgra " \
    "GL_EXT_texture_filter_anisotropic GL_EXT_texture_lod_bias GL_EXT_texture_storage GL_IMG_read_format " \
    "GL_IMG_texture_compression_pvrtc GL_OES_blend_equation_separate GL_OES_blend_func_separate GL_OES_blend_subtract " \
    "GL_OES_compressed_paletted_texture GL_OES_depth24 GL_OES_draw_texture GL_OES_fbo_render_mipmap " \
    "GL_OES_framebuffer_object GL_OES_matrix_palette GL_OES_packed_depth_stencil GL_OES_point_size_array " \
    "GL_OES_point_sprite GL_OES_read_format GL_OES_rgb8_rgba8 GL_OES_stencil8 GL_OES_stencil_wrap " \
    "GL_OES_texture_mirrored_repeat "
#if IOS >= 16
#define ASTC "GL_KHR_texture_compression_astc_ldr "
#else
#define ASTC
#endif
#define EXT_2 "GL_OES_mapbuffer GL_EXT_map_buffer_range GL_APPLE_clip_distance GL_APPLE_sync " \
    "GL_APPLE_texture_format_BGRA8888 GL_APPLE_texture_max_level GL_EXT_blend_minmax GL_EXT_discard_framebuffer " \
    "GL_EXT_occlusion_query_boolean GL_EXT_read_format_bgra GL_EXT_texture_filter_anisotropic GL_EXT_texture_rg " \
    "GL_EXT_texture_storage GL_IMG_read_format GL_IMG_texture_compression_pvrtc GL_OES_depth24 GL_OES_depth_texture " \
    "GL_OES_fbo_render_mipmap GL_OES_packed_depth_stencil GL_OES_rgb8_rgba8 GL_OES_standard_derivatives " \
    "GL_OES_texture_float GL_OES_texture_half_float GL_OES_texture_half_float_linear GL_OES_vertex_array_object " ASTC

static const char *h_glGetString(GC *g, u32 name)
{
    int es2 = g->api >= 2;

    switch (name) {
    case 0x1F00: return "Apple Inc.";
    case 0x1F01: return "Apple A7 GPU";
    case 0x1F02: return g->api == 3 ? "OpenGL ES 3.0 Apple A7 GPU - 128.3.2" : es2 ? "OpenGL ES 2.0 Apple A7 GPU - 128.3.2" : "OpenGL ES-CM 1.1 Apple A7 GPU - 128.3.2";
    case 0x1F03: return !es2 ? EXT_1 : g->caps & CAP_FRAMEBUFFER_FETCH ? EXT_2 "GL_EXT_shader_framebuffer_fetch " : EXT_2;
    case 0x8B8C: if (g->api == 3) return "OpenGL ES GLSL ES 3.00"; if (es2) return "OpenGL ES GLSL ES 1.00";
    }
    T6(OP_SET_ERROR | 1ul << 32, g, 0x0500 /* GL_INVALID_ENUM */, 0, 0, 0, 0, 0);
    return NULL;
}

/* The host carries out each call before the next, so a fence is behind us as soon as it is made, once everything
 * drawn is also in the surfaces it was drawn to. */
static void *h_glFenceSync(GC *g, u32 condition, u32 flags)
{
    static const u8 one;

    T6(ID_glFinish, g, 0, 0, 0, 0, 0, 0);
    return (void *)&one;
}
static u8 h_glIsSync(GC *g, void *sync) { return sync != NULL; }
static void h_glDeleteSync(GC *g, void *sync) { }
static u32 h_glClientWaitSync(GC *g, void *sync, u32 flags, u64 timeout) { return 0x911A; }     /* ALREADY_SIGNALED */
static void h_glWaitSync(GC *g, void *sync, u32 flags, u64 timeout) { }
static void h_glGetInteger64v(GC *g, u32 pname, i64 *v) { if (v) v[0] = 0; }        /* MAX_SERVER_WAIT_TIMEOUT */
static void h_glGetSynciv(GC *g, void *sync, u32 pname, i32 room, i32 *n, i32 *v)
{   /* OBJECT_TYPE: SYNC_FENCE; SYNC_CONDITION: GPU_COMMANDS_COMPLETE; SYNC_STATUS: SIGNALED */
    if (room > 0 && v) v[0] = pname == 0x9112 ? 0x9116 : pname == 0x9113 ? 0x9117 : pname == 0x9114 ? 0x9119 : 0;
    if (n) *n = room > 0;
}

/* glMapBuffer: the buffer is in the host's memory, so the program gets a copy of its own, kept until the buffer goes. */
static void *map(GC *g, u32 target, u64 offset, u64 size, u32 access, int range)
{
    struct globals *G = globals();
    i32 name = 0, all = 0, mapped = 0;
    void *data = NULL;
    map_t *m;
    i64 r;

    T6(ID_glGetIntegerv | 2ul << 32, g, target == 0x8893 ? 0x8895 : 0x8894, (u64)&name, 0, 0, 0, 0);
    if (name) {
        T6(ID_glGetBufferParameteriv | 3ul << 32, g, target, 0x8764 /* SIZE */, (u64)&all, 0, 0, 0);
        T6(ID_glGetBufferParameteriv | 3ul << 32, g, target, 0x88BC /* MAPPED */, (u64)&mapped, 0, 0, 0);
        if (!range) size = all;
    }
    if (size && all > 0 && offset <= (u64)all && size <= (u64)all - offset && !(range && mapped)) {
        os_unfair_lock_lock(&G->lock);
        for (m = g->group->maps; m && m->name != (u32)name; m = m->next) { }
        if (!m && (m = calloc(1, sizeof(*m)))) { m->name = name; m->next = g->group->maps; g->group->maps = m; }
        if (m && m->size < size) { free(m->data); m->data = calloc(1, size); m->size = m->data ? size : 0; }
        if (m) data = m->data;
        os_unfair_lock_unlock(&G->lock);
    }
    r = range ? T6(ID_glMapBufferRange | 5ul << 32, g, target, offset, size, access, (u64)data, 0)
              : T6(ID_glMapBuffer | 3ul << 32, g, target, access, (u64)data, 0, 0, 0);
    return (void *)P(r);
}
static void *h_glMapBuffer(GC *g, u32 target, u32 access) { return map(g, target, 0, 0, access, 0); }
static void *h_glMapBufferRange(GC *g, u32 target, i64 offset, i64 size, u32 access)
{
    return map(g, target, offset, size, access, 1);
}

static void h_glDeleteBuffers(GC *g, i32 n, const u32 *names)
{
    struct globals *G = globals();
    map_t *m, **p;
    i32 i;

    T6(ID_glDeleteBuffers | 2ul << 32, g, (u32)n, (u64)names, 0, 0, 0, 0);
    if (!g->group->maps || !names) return;
    os_unfair_lock_lock(&G->lock);
    for (i = 0; i < n; i++) {
        for (p = &g->group->maps; (m = *p); p = &m->next) {
            if (m->name == names[i]) { *p = m->next; free(m->data); free(m); break; }
        }
    }
    os_unfair_lock_unlock(&G->lock);
}

static void h_glTexStorage2D(GC *g, u32 target, i32 levels, u32 format, i32 w, i32 h)
{
    T6(ID_glTexStorage2DEXT | 5ul << 32, g, target, (u32)levels, format, (u32)w, (u32)h, 0);
}

static void fill(void **t)
{
    u32 i;

    for (i = 0; i < 0x2058 / 8; i++) t[i] = (void *)n_unknown;
    fill_table(t);
#define HAND(name) t[AT_##name] = (void *)h_##name
    HAND(glActiveTexture); HAND(glBindTexture); HAND(glDeleteTextures); HAND(glGetIntegerv); HAND(glGetFloatv);
    HAND(glGetString); HAND(glFenceSync); HAND(glIsSync); HAND(glDeleteSync); HAND(glClientWaitSync); HAND(glWaitSync);
    HAND(glGetInteger64v); HAND(glGetSynciv); HAND(glMapBuffer); HAND(glMapBufferRange); HAND(glDeleteBuffers);
    HAND(glTexStorage2D);
}

/* ---------------------------------------------------------------------------------------------- surfaces --- */

/* CoreAnimation makes some surfaces without a pixel format and names it only by GL's format and type. */
static u32 fourcc(u32 format, u32 type)
{
    int byte = type == 0x1401;

    if (format == 0x80E1 && (byte || type == 0x8367)) return FOURCC_BGRA;
    if (format == 0x1908 && (byte || type == 0x8367)) return 0x52474241;    /* 'RGBA' */
    if (format == 0x1906 && byte) return 0x41303038;                        /* 'A008' */
    if (format == 0x1909 && byte) return 0x4c303038;                        /* 'L008' */
    if (format == 0x190A && byte) return 0x32433038;                        /* '2C08' */
    if (format == 0x1903 && byte) return 0x4c303038;                        /* GL_RED */
    if (format == 0x8227 && byte) return 0x32433038;                        /* GL_RG */
    if (format == 0x1907 && type == 0x8363) return 0x4c353635;              /* 'L565' */
    return 0;
}

static u32 element(u32 cc)
{
    return cc == 0x41303038 || cc == 0x4c303038 ? 1 : cc == 0x32433038 || cc == 0x4c353635 ? 2 :
           cc == 0x52474241 || cc == FOURCC_BGRA ? 4 : 0;
}

/* The bound texture shows this IOSurface: gliSetInteger's 0x38e. {ID, target, internal format, width, height, format,
 * type, plane, flags} */
static i32 texture_surface(GC *g, const u32 *v)
{
    u32 target = v[1], w = v[3], h = v[4], plane = v[7], gl = fourcc(v[5], v[6]), cc, e = 0;
    u64 base, stride, uv = 0, uvstride = 0, y;
    volatile u8 *p;
    void *s;
    i64 r;

    if (!v[0]) {
        T12(OP_BIND_SURFACE | 9ul << 32, g, target, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0);
        return 0;
    }
    if (!(s = IOSurfaceLookup(v[0]))) return 0x2720;
    if (IOSurfaceLock(s, 1, NULL)) { CFRelease(s); return 0x2720; }
    base = (u64)IOSurfaceGetBaseAddress(s);
    stride = IOSurfaceGetBytesPerRow(s);
    w = IOSurfaceGetWidth(s);
    h = IOSurfaceGetHeight(s);
    cc = IOSurfaceGetPixelFormat(s);
    if (!cc) cc = gl;
    if (IOSurfaceGetPlaneCount(s) == 2) {
        base = (u64)IOSurfaceGetBaseAddressOfPlane(s, 0);
        stride = IOSurfaceGetBytesPerRowOfPlane(s, 0);
        uv = (u64)IOSurfaceGetBaseAddressOfPlane(s, 1);
        uvstride = IOSurfaceGetBytesPerRowOfPlane(s, 1);
        /* One plane as a texture of its own; the program converts the colours. */
        e = plane < 2 ? element(gl) : 0;
        if (e == 4 && v[3] == w && v[4] == h && (u64)v[3] * 4 > stride) e = 0;
        if (e) {
            if (plane) { base = uv; stride = uvstride; }
            w = v[3] ? v[3] : IOSurfaceGetWidthOfPlane(s, plane);
            h = v[4] ? v[4] : IOSurfaceGetHeightOfPlane(s, plane);
            cc = gl;
            uv = uvstride = 0;
        }
    }
    if (!base || !w || !h) { IOSurfaceUnlock(s, 1, NULL); CFRelease(s); return 0x2720; }
    /* Pages of a new surface that nobody has touched yet have to be there when the host writes to them later. */
    for (y = 0, p = (volatile u8 *)base; y < h * stride; y += 4096) (void)p[y];
    for (y = 0, p = (volatile u8 *)uv; uv && y < h / 2 * uvstride; y += 4096) (void)p[y];
    r = T12(OP_BIND_SURFACE | 9ul << 32, g, target, base, stride, w, h, cc, uv, uvstride, IOSurfaceGetID(s), 0, 0, 0);
    IOSurfaceUnlock(s, 1, NULL);
    if (r) {
        CFRelease(s);
        return 0x2720;
    }
    if (g->unit < UNITS && g->bound[g->unit]) hold(g, g->bound[g->unit], s);
    else CFRelease(s);
    return 0;
}

/* The CAEAGLLayer's window: {version, attach, detach, begin, swap, collect, properties, ...}. */
typedef i32 (*attach_fn)(void *window, u32 format, void *const *callbacks);
typedef void (*window_fn)(void *window);
typedef void *(*begin_fn)(void *window);
typedef i32 (*swap_fn)(void *window, u32 mode, double when);
typedef u32 (*properties_fn)(void *window);

static i32 buffer_made(void *context, void *surface) { return 1; }
static i32 buffer_gone(void *context, void *surface) { return 1; }
static u32 preflight(void *context, u32 a, u32 b, u32 c) { return a; }

static int begin(GC *g)
{
    if (!g->window) return 0;
    if (!g->begun) {
        g->buffer = ((begin_fn)g->window[3])(g->window);
        g->begun = g->buffer != NULL;
    }
    return g->buffer != NULL;
}

static void leave(GC *g)
{
    if (g->window) {
        if (g->begun) ((swap_fn)g->window[4])(g->window, 1, 0);
        ((window_fn)g->window[2])(g->window);
    }
    g->window = NULL;
    g->buffer = NULL;
    g->begun = 0;
}

__attribute__((used)) i32 my_gliBindViewES(GC *g, void **window, u32 retained, u32 format)
{
    void *callbacks[4];
    u32 flags = 0, w, h;

    leave(g);
    if (!window) return 1;
    callbacks[0] = g;
    callbacks[1] = (void *)buffer_made;
    callbacks[2] = (void *)buffer_gone;
    callbacks[3] = (void *)preflight;
    if (!((attach_fn)window[1])(window, FOURCC_BGRA, callbacks)) return 0;
    g->window = window;
    if (*(i32 *)window > 1 && window[6]) flags = ((properties_fn)window[6])(window);
    if (!begin(g)) { leave(g); return 0; }
    w = IOSurfaceGetWidth(g->buffer);
    h = IOSurfaceGetHeight(g->buffer);
    if (flags & 4) { u32 t = w; w = h; h = t; }
    g->width = w;
    g->height = h;
    if (T6(OP_DRAWABLE_STORAGE | 3ul << 32, g, w, h, format == 0x8D62 ? 0x8D62 : 0x8058, 0, 0, 0) < 0) {
        leave(g);
        return 0;
    }
    return 1;
}

__attribute__((used)) i32 my_gliPresentViewES(GC *g, u32 at_time, double when)
{
    volatile u8 *p;
    u64 i, n;
    i64 r;
    void *s;

    if (!g->window) return 0;
    if (!begin(g)) return 1;                    /* no free buffer: this frame is dropped */
    s = g->buffer;
    IOSurfaceLock(s, 0, NULL);
    p = IOSurfaceGetBaseAddress(s);
    n = IOSurfaceGetBytesPerRow(s) * IOSurfaceGetHeight(s);
    for (i = 0; p && i < n; i += 4096) p[i] = p[i];
    r = p ? T6(OP_PRESENT_SURFACE | 5ul << 32, g, (u64)p, IOSurfaceGetBytesPerRow(s), IOSurfaceGetWidth(s),
               IOSurfaceGetHeight(s), IOSurfaceGetPixelFormat(s), 0) : -1;
    IOSurfaceUnlock(s, 0, NULL);
    if (r < 0) return 0;
    ((swap_fn)g->window[4])(g->window, *(i32 *)g->window >= 5 ? (at_time ? 5 : 3) : 1, when);
    g->begun = 0;
    g->buffer = NULL;
    return 1;
}

/* ------------------------------------------------------------------------------ what OpenGLES asks for --- */

__attribute__((used)) i32 my_gliInitializeLibrary(void) { say("[gles] plug-in loaded\n"); return 0; }
__attribute__((used)) void my_gliTerminateLibrary(void) { }
__attribute__((used)) i32 my_gliGetVersion(i32 *major, i32 *minor, i32 *kind)
{

    *major = 2; *minor = 3; *kind = 0x20000;
    return 1;
}

__attribute__((used)) i32 my_gliChoosePixelFormat(struct pixel_format **out, i32 *n, const i32 *attributes)
{
    struct globals *G = globals();


    G->format.renderer = 0x01026200;
    G->format.flags = 0x100 | (IOS >= 13 ? 0x20000 : 0);       /* has a renderer; can do ES 3 */
    *out = &G->format;
    if (n) *n = 1;
    return 0;
}
__attribute__((used)) i32 my_gliDestroyPixelFormat(void *format) { return 0; }

/* Whether this is backboardd, where CoreAnimation draws what is on the screen */
static __attribute__((unused)) int draws_screen(void)
{
    const char *name = getprogname(), *own = "backboardd";

    while (*own && *name == *own) { name++; own++; }
    return *name == *own;
}

__attribute__((used)) i32 my_gliCreateContextWithShared(GC **out, void *format, void *shared, void **front, void **back,
                                                        u32 apis)
{
    struct globals *G = globals();
    group_t *p, **q;
    i64 r;
    GC *g;

    *out = NULL;
    say(apis == 0x10 ? "[gles] context 1\n" : apis == 0x20 ? "[gles] context 2\n" : "[gles] context 3 asked\n");
    /* CoreAnimation draws from iOS 13 on with an ES 3 context alone, but uses next to nothing that ES 2 doesn't have. For
     * programs of iOS 11 to 14 ES 3 isn't there: they then ask for 2. */
    if (apis != 0x10 && apis != 0x20 && (IOS < 13 || apis != 0x40 || (IOS < 16 && !draws_screen()))) return 0x2710;
    if (!(g = calloc(1, sizeof(*g)))) return 0x2720;
    if (!(g->queue = calloc(BATCH_WORDS, 4))) { free(g); return 0x2720; }
    g->api = apis == 0x10 ? 1 : apis == 0x20 ? 2 : 3;
    os_unfair_lock_lock(&G->lock);
    for (p = G->groups; p && p->shared != shared; p = p->next) { }
    if (!p && (p = calloc(1, sizeof(*p)))) {
        r = trap6(OP_NEW_SHAREGROUP, 0, 0, 0, 0, 0, 0, 0);
        p->host = P(r);
        p->shared = shared;
        p->next = G->groups;
        G->groups = p;
    }
    if (p) p->users++;
    os_unfair_lock_unlock(&G->lock);
    r = p && p->host ? trap6(OP_NEW_CONTEXT | 2ul << 32, 0, p->host, g->api == 1 ? 1 : 2, 0, 0, 0, 0) : -1;
    if (r <= 0) {
        say("[gles] no context\n");
        os_unfair_lock_lock(&G->lock);
        if (p && !--p->users) {
            for (q = &G->groups; *q && *q != p; q = &(*q)->next) { }
            if (*q) *q = p->next;
            free(p);
        }
        os_unfair_lock_unlock(&G->lock);
        free(g->queue);
        free(g);
        return 0x2720;
    }
    g->host = r;
    g->group = p;
    g->caps = T6(OP_CAPABILITIES, g, 0, 0, 0, 0, 0, 0);
    if (front) fill(front);
    if (back) fill(back);
    *out = g;
    return 0;
}
__attribute__((used)) i32 my_gliCreateContext(GC **out, void *format, void *shared, void **front, void **back, u32 apis)
{
    return my_gliCreateContextWithShared(out, format, shared, front, back, apis);
}

__attribute__((used)) i32 my_gliDestroyContext(GC *g)
{
    struct globals *G = globals();
    group_t *p, **q;
    held_t *h;
    map_t *m;

    if (!g) return 0;
    leave(g);
    T6(OP_DELETE_CONTEXT, g, 0, 0, 0, 0, 0, 0);
    p = g->group;
    os_unfair_lock_lock(&G->lock);
    if (--p->users) {
        p = NULL;
    } else {
        for (q = &G->groups; *q && *q != p; q = &(*q)->next) { }
        if (*q) *q = p->next;
    }
    os_unfair_lock_unlock(&G->lock);
    if (p) {
        trap6(OP_DELETE_SHAREGROUP | 1ul << 32, 0, p->host, 0, 0, 0, 0, 0);
        while ((h = p->held)) { p->held = h->next; CFRelease(h->surface); free(h); }
        while ((m = p->maps)) { p->maps = m->next; free(m->data); free(m); }
        free(p);
    }
    free(g->queue);
    free(g);
    return 0;
}

__attribute__((used)) i32 my_gliSetInteger(GC *g, u32 pname, const u32 *v)
{
    switch (pname) {
    case 0x38e: return texture_surface(g, v);
    case 0x2c1:                                 /* tell the display that the frame is drawn: {display, swap, layer} */
        T6(ID_glFinish, g, 0, 0, 0, 0, 0, 0);
        return 0;
    default: return 0;
    }
}
__attribute__((used)) i32 my_gliGetInteger(GC *g, u32 pname, i32 *v) { return 0; }
__attribute__((used)) i32 my_gliNothing(void) { return 0; }
