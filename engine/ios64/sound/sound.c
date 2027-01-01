/*
 * The sound of 64-bit iOS on the virt machine: a driver for mediaserverd, which hands what iOS plays to QEMU.
 *
 * mediaserverd loads drivers of the kind that Apple describes for the Mac in CoreAudio/AudioServerPlugIn.h. Its own plug-in
 * for routes, VirtualAudio, knows the parts of an iPhone by the identifiers of their devices: "Codec" is the chip for
 * headphones and microphone, and "Speaker" the amplifier of the speaker. This driver has both. What they play goes through a
 * system register to the machine (engine-patches/0004), and the microphone hears nothing. iOS 16 plays nothing at all without
 * another input, "Hawking", next to the speaker. So there is that one too, as silent as the microphone.
 *
 * The SDK of iOS lacks that header, so what is needed from it is here.
 */
typedef unsigned char Boolean;
typedef int OSStatus, pid_t;
typedef unsigned int UInt32, ID;
typedef unsigned long UInt64;
typedef double Float64;
typedef const void *CFTypeRef, *CFStringRef;
typedef struct { unsigned char bytes[16]; } UUID;
typedef struct { UInt32 selector, scope, element; } Address;
typedef struct { Float64 rate; UInt32 id, flags, packet_bytes, packet_frames, frame_bytes, channels, bits, reserved; } Format;
typedef struct { Float64 low, high; } Range;
typedef struct { Format format; Range rates; } RangedFormat;
typedef struct { UInt32 label, flags; float coordinates[3]; } Channel;
typedef struct { UInt32 tag, bitmap, count; Channel channels[2]; } Layout;

extern const void *kCFAllocatorDefault;
CFStringRef CFStringCreateWithCString(const void *allocator, const char *text, UInt32 encoding);
CFTypeRef CFUUIDGetConstantUUIDWithBytes(const void *allocator, unsigned char b0, unsigned char b1, unsigned char b2,
    unsigned char b3, unsigned char b4, unsigned char b5, unsigned char b6, unsigned char b7, unsigned char b8, unsigned char b9,
    unsigned char b10, unsigned char b11, unsigned char b12, unsigned char b13, unsigned char b14, unsigned char b15);
Boolean CFEqual(CFTypeRef a, CFTypeRef b);
void CFRelease(CFTypeRef object);
UInt64 mach_absolute_time(void);
int mach_timebase_info(UInt32 *info);
UInt32 dyld_get_program_sdk_version(void);
int sysctlbyname(const char *name, void *value, UInt64 *size, const void *new_value, UInt64 new_size);
int memcmp(const void *a, const void *b, UInt64 size);
void *memcpy(void *to, const void *from, UInt64 size);
void *memset(void *to, int value, UInt64 size);

enum { RATE = 44100, PERIOD = 16384, CHUNK = 1024 };
enum { NOT_KNOWN = 'who?', BAD_SIZE = '!siz', BAD_OBJECT = '!obj', NOT_ALLOWED = 'nope' };
enum { PLUG_IN = 1, CODEC, CODEC_OUT, CODEC_IN, SPEAKER, SPEAKER_OUT, SPEAKER_TAP, MICROPHONE, TAP_SWITCH, HAWKING, HAWKING_IN, OBJECTS };
#define GLOBAL 'glob'
#define INPUT 'inpt'
#define OUTPUT 'outp'

static struct { int running; UInt64 start; } devices[OBJECTS];
static Float64 ticks_per_frame;
/* Whether iOS expects the parts of an iPhone SE: a stream that tells what the speaker plays, and a choice of microphones */
static Boolean is_newer, tap_is_shown;
/* iOS 16 and later */
static Boolean has_hawking;

static inline Boolean is_device(ID object) { return object == CODEC || object == SPEAKER || (object == HAWKING && has_hawking); }
static inline Boolean is_stream(ID object)
{
    return object == CODEC_OUT || object == CODEC_IN || object == SPEAKER_OUT || (object == SPEAKER_TAP && is_newer)
        || (object == HAWKING_IN && has_hawking);
}
static inline Boolean is_control(ID object) { return is_newer && (object == MICROPHONE || object == TAP_SWITCH); }
static inline Boolean is_input(ID object) { return object == CODEC_IN || object == SPEAKER_TAP || object == HAWKING_IN; }
static inline ID device_of(ID object)
{
    return object == SPEAKER_OUT || object == SPEAKER_TAP ? SPEAKER : object == HAWKING_IN ? HAWKING : CODEC;
}
static inline const char *name_of(ID device) { return device == CODEC ? "Codec" : device == SPEAKER ? "Speaker" : "Hawking"; }

/* MARK: The machine */

/* The machine reads the samples of two channels with 16 bits. */
static void hand_over(const short *samples, UInt64 bytes)
{
    register UInt64 x0 __asm__("x0") = (UInt64)samples;
    register UInt64 x1 __asm__("x1") = bytes;
    __asm__ volatile("msr S3_3_C15_C2_1, x0" : "+r"(x0) : "r"(x1) : "memory");
}

static void play(const float *from, UInt32 frames)
{
    short samples[2 * CHUNK];
    while (frames) {
        UInt32 n = frames < CHUNK ? frames : CHUNK;
        for (UInt32 i = 0; i < 2 * n; i++) {
            float value = from[i] * 32767.0f;
            samples[i] = value >= 32767.0f ? 32767 : value <= -32768.0f ? -32768 : (short)value;
        }
        hand_over(samples, 4 * n);
        from += 2 * n;
        frames -= n;
    }
}

/* MARK: Properties */

static Format format(void)
{
    /* float, packed */
    return (Format){ RATE, 'lpcm', 1 | 8, 8, 1, 8, 2, 32, 0 };
}

static OSStatus put(const void *value, UInt32 length, UInt32 room, UInt32 *size, void *data)
{
    if (data) {
        if (room < length) {
            return BAD_SIZE;
        }
        memcpy(data, value, length);
    }
    *size = length;
    return 0;
}

static OSStatus put_number(UInt32 value, UInt32 room, UInt32 *size, void *data)
{
    return put(&value, sizeof(value), room, size, data);
}

static OSStatus put_text(const char *text, UInt32 room, UInt32 *size, void *data)
{
    CFStringRef string = 0;
    if (data) {
        if (room < sizeof(string)) {
            return BAD_SIZE;
        }
        string = CFStringCreateWithCString(kCFAllocatorDefault, text, 0x08000100 /* UTF-8 */);
    }
    return put(&string, sizeof(string), room, size, data);
}

/* As many as there is room for */
static OSStatus put_list(const ID *list, UInt32 count, UInt32 room, UInt32 *size, void *data)
{
    if (data && room / sizeof(ID) < count) {
        count = room / sizeof(ID);
    }
    return put(list, count * sizeof(ID), room, size, data);
}

static OSStatus plug_in_property(const Address *address, UInt32 qualifier_size, const void *qualifier, UInt32 room, UInt32 *size,
                                 void *data)
{
    static const ID list[] = { CODEC, SPEAKER, HAWKING };
    const int count = has_hawking ? 3 : 2;
    switch (address->selector) {
    case 'bcls': return put_number('aobj', room, size, data);
    case 'clas': return put_number('aplg', room, size, data);
    case 'stdv': return put_number(0, room, size, data);
    case 'lmak': return put_text("QEMU", room, size, data);
    case 'rsrc': return put_text("", room, size, data);
    case 'ownd':
    case 'dev#': return put_list(list, count, room, size, data);
    case 'box#':
    case 'clk#': return put_list(list, 0, room, size, data);
    case 'uidd': {
        UInt32 found = 0;
        if (data) {
            if (qualifier_size != sizeof(CFStringRef) || !qualifier) {
                return BAD_SIZE;
            }
            for (int i = 0; i < count; i++) {
                CFStringRef name = CFStringCreateWithCString(kCFAllocatorDefault, name_of(list[i]), 0x08000100);
                if (CFEqual(name, *(const CFStringRef *)qualifier)) {
                    found = list[i];
                }
                CFRelease(name);
            }
        }
        return put_number(found, room, size, data);
    }
    }
    return NOT_KNOWN;
}

static OSStatus device_property(ID device, const Address *address, UInt32 room, UInt32 *size, void *data)
{
    static const ID codec_objects[] = { CODEC_OUT, CODEC_IN, MICROPHONE }, speaker_objects[] = { SPEAKER_OUT, SPEAKER_TAP, TAP_SWITCH };
    static const ID hawking_objects[] = { HAWKING_IN };
    const ID *objects = device == CODEC ? codec_objects : device == SPEAKER ? speaker_objects : hawking_objects, *streams = objects;
    UInt32 count = device == CODEC || is_newer ? 2 : 1, controls = is_newer ? 1 : 0;
    if (device == HAWKING) {
        count = address->scope != OUTPUT;
        controls = 0;
    } else if (address->scope == INPUT) {
        streams++;
        count--;
    } else if (address->scope == OUTPUT) {
        count = 1;
    }
    switch (address->selector) {
    case 'bcls': return put_number('aobj', room, size, data);
    case 'clas': return put_number('adev', room, size, data);
    case 'stdv': return put_number(PLUG_IN, room, size, data);
    case 'lmak': return put_text("QEMU", room, size, data);
    case 'lnam':
    case 'uid ':
    case 'muid': return put_text(name_of(device), room, size, data);
    case 'tran': return put_number('bltn', room, size, data);
    case 'akin': return put_list(&device, 1, room, size, data);
    case 'ownd': return put_list(streams, count + (address->scope == OUTPUT ? 0 : controls), room, size, data);
    case 'stm#': return put_list(streams, count, room, size, data);
    case 'ctrl': return put_list(objects + 2, controls, room, size, data);
    case 'clkd': return put_number(1, room, size, data);
    case 'livn': return put_number(1, room, size, data);
    case 'goin': return put_number(devices[device].running > 0, room, size, data);
    case 'dflt':
    case 'sflt': return put_number(count > 0, room, size, data);
    case 'ltnc':
    case 'saft':
    case 'hidn': return put_number(0, room, size, data);
    case 'ring': return put_number(PERIOD, room, size, data);
    case 'nsrt': {
        Float64 rate = RATE;
        return put(&rate, sizeof(rate), room, size, data);
    }
    case 'nsr#': {
        Range range = { RATE, RATE };
        return data && room < sizeof(range) ? put(&range, 0, room, size, data) : put(&range, sizeof(range), room, size, data);
    }
    case 'dch2': {
        UInt32 channels[2] = { 1, 2 };
        return put(channels, sizeof(channels), room, size, data);
    }
    case 'srnd': {
        Layout layout = { 0, 0, 2, { { 1 }, { 2 } } };
        return put(&layout, sizeof(layout), room, size, data);
    }
    }
    return NOT_KNOWN;
}

static OSStatus stream_property(ID stream, const Address *address, UInt32 room, UInt32 *size, void *data)
{
    switch (address->selector) {
    case 'bcls': return put_number('aobj', room, size, data);
    case 'clas': return put_number('astr', room, size, data);
    case 'stdv': return put_number(device_of(stream), room, size, data);
    case 'ownd': return put_list(&stream, 0, room, size, data);
    case 'sact': return put_number(1, room, size, data);
    case 'sdir': return put_number(is_input(stream), room, size, data);
    case 'taps': return stream == SPEAKER_TAP ? put_number(1, room, size, data) : NOT_KNOWN;
    case 'term': return put_number(stream == CODEC_IN || stream == HAWKING_IN ? 'micr' : stream != CODEC_OUT ? 'spkr' : 'hdph', room, size, data);
    case 'schn': return put_number(1, room, size, data);
    case 'ltnc': return put_number(0, room, size, data);
    case 'sfmt':
    case 'pft ': {
        Format own = format();
        return put(&own, sizeof(own), room, size, data);
    }
    case 'sfma':
    case 'pfta': {
        RangedFormat own = { format(), { RATE, RATE } };
        return data && room < sizeof(own) ? put(&own, 0, room, size, data) : put(&own, sizeof(own), room, size, data);
    }
    }
    return NOT_KNOWN;
}

/* The choice of microphones has one. The switch shows the speaker's second stream to who asks for it: iOS does that by itself. */
static OSStatus control_property(ID control, const Address *address, UInt32 room, UInt32 *size, void *data)
{
    Boolean is_choice = control == MICROPHONE;
    switch (address->selector) {
    case 'bcls': return put_number(is_choice ? 'slct' : 'togl', room, size, data);
    case 'clas': return put_number(is_choice ? 'dsrc' : 'evis', room, size, data);
    case 'stdv': return put_number(is_choice ? CODEC : SPEAKER, room, size, data);
    case 'ownd': return put_list(0, 0, room, size, data);
    case 'cscp': return put_number(INPUT, room, size, data);
    case 'celm': return put_number(0, room, size, data);
    case 'bcvl': return is_choice ? NOT_KNOWN : put_number(tap_is_shown, room, size, data);
    }
    if (is_choice) {
        switch (address->selector) {
        case 'scci':
        case 'scai': return put_number('imic', room, size, data);
        case 'scin': return put_text("Microphone", room, size, data);
        }
    }
    return NOT_KNOWN;
}

static OSStatus property(ID object, const Address *address, UInt32 qualifier_size, const void *qualifier, UInt32 room, UInt32 *size,
                         void *data)
{
    return object == PLUG_IN ? plug_in_property(address, qualifier_size, qualifier, room, size, data)
        : is_device(object) ? device_property(object, address, room, size, data)
        : is_stream(object) ? stream_property(object, address, room, size, data)
        : is_control(object) ? control_property(object, address, room, size, data) : BAD_OBJECT;
}

static Boolean has_property(void *driver, ID object, pid_t client, const Address *address)
{
    UInt32 size;
    return property(object, address, 0, 0, 0, &size, 0) == 0;
}

/* There is one rate and one format, which may be set again. */
static Boolean settable(ID object, UInt32 selector)
{
    return is_device(object) ? selector == 'nsrt' : object == MICROPHONE ? selector == 'scci' : object == TAP_SWITCH ? selector == 'bcvl' : is_stream(object) && (selector == 'sact' || selector == 'sfmt' || selector == 'pft ');
}

static OSStatus is_settable(void *driver, ID object, pid_t client, const Address *address, Boolean *answer)
{
    UInt32 size;
    *answer = settable(object, address->selector);
    return property(object, address, 0, 0, 0, &size, 0);
}

static OSStatus property_size(void *driver, ID object, pid_t client, const Address *address, UInt32 qualifier_size,
                              const void *qualifier, UInt32 *size)
{
    return property(object, address, qualifier_size, qualifier, 0, size, 0);
}

static OSStatus get_property(void *driver, ID object, pid_t client, const Address *address, UInt32 qualifier_size,
                             const void *qualifier, UInt32 room, UInt32 *size, void *data)
{
    return property(object, address, qualifier_size, qualifier, room, size, data);
}

static OSStatus set_property(void *driver, ID object, pid_t client, const Address *address, UInt32 qualifier_size,
                             const void *qualifier, UInt32 size, const void *data)
{
    UInt32 known;
    OSStatus error = property(object, address, 0, 0, 0, &known, 0);
    if (error) {
        return error;
    }
    if (!settable(object, address->selector)) {
        return NOT_ALLOWED;
    }
    if (size != known) {
        return BAD_SIZE;
    }
    if (address->selector == 'nsrt') {
        return *(const Float64 *)data == RATE ? 0 : NOT_ALLOWED;
    }
    if (address->selector == 'scci') {
        return *(const UInt32 *)data == 'imic' ? 0 : NOT_ALLOWED;
    }
    if (address->selector == 'bcvl') {
        tap_is_shown = *(const UInt32 *)data != 0;
        return 0;
    }
    if (address->selector != 'sact') {
        const Format *other = data;
        return other->rate == RATE && other->id == 'lpcm' && other->channels == 2 && other->bits == 32 ? 0 : '!dat';
    }
    return 0;
}

/* MARK: Playing */

static OSStatus start(void *driver, ID device, UInt32 client)
{
    if (!is_device(device)) {
        return BAD_OBJECT;
    }
    if (__atomic_fetch_add(&devices[device].running, 1, __ATOMIC_SEQ_CST) == 0) {
        devices[device].start = mach_absolute_time();
    }
    return 0;
}

static OSStatus stop(void *driver, ID device, UInt32 client)
{
    if (!is_device(device)) {
        return BAD_OBJECT;
    }
    __atomic_fetch_sub(&devices[device].running, 1, __ATOMIC_SEQ_CST);
    return 0;
}

/* The clock of the machine is the clock of the devices as well. */
static OSStatus time_stamp(void *driver, ID device, UInt32 client, Float64 *sample, UInt64 *host, UInt64 *seed)
{
    if (!is_device(device)) {
        return BAD_OBJECT;
    }
    Float64 period = PERIOD * ticks_per_frame;
    UInt64 periods = (UInt64)((mach_absolute_time() - devices[device].start) / period);
    *sample = (Float64)periods * PERIOD;
    *host = devices[device].start + (UInt64)(periods * period);
    *seed = 1;
    return 0;
}

static OSStatus will_do(void *driver, ID device, UInt32 client, UInt32 operation, Boolean *will, Boolean *in_place)
{
    *will = (operation == 'rite' && device != HAWKING) || (operation == 'read' && (device != SPEAKER || is_newer));
    *in_place = 1;
    return 0;
}

static OSStatus begin_or_end(void *driver, ID device, UInt32 client, UInt32 operation, UInt32 frames, const void *cycle)
{
    return 0;
}

static OSStatus operate(void *driver, ID device, ID stream, UInt32 client, UInt32 operation, UInt32 frames, const void *cycle,
                        void *buffer, void *other)
{
    if (operation == 'rite') {
        play(buffer, frames);
    } else if (operation == 'read') {
        memset(buffer, 0, frames * 8UL);
    }
    return 0;
}

/* MARK: The driver */

static OSStatus query(void *driver, UUID id, void **interface);
static UInt32 count(void *driver) { return 1; }

static OSStatus initialize(void *driver, const void *host)
{
    UInt32 base[2];
    mach_timebase_info(base);
    ticks_per_frame = 1e9 * base[1] / base[0] / RATE;
    return 0;
}

static OSStatus no_device(void *driver, const void *description, const void *client, ID *device) { return 'unop'; }
static OSStatus keep_device(void *driver, ID device) { return 'unop'; }
static OSStatus client_changed(void *driver, ID device, const void *client) { return 0; }
static OSStatus configuration(void *driver, ID device, UInt64 action, void *info) { return 0; }

static struct {
    void *reserved;
    void *functions[22];
} interface = { 0, {
    query, count, count, initialize, no_device, keep_device, client_changed, client_changed, configuration, configuration,
    has_property, is_settable, property_size, get_property, set_property, start, stop, time_stamp, will_do, begin_or_end, operate,
    begin_or_end
} };
static void *driver = &interface;

static OSStatus query(void *self, UUID id, void **out)
{
    static const UUID unknown = { { 0, 0, 0, 0, 0, 0, 0, 0, 0xc0, 0, 0, 0, 0, 0, 0, 0x46 } };
    static const UUID own = { { 0xee, 0xa5, 0x77, 0x3d, 0xcc, 0x43, 0x49, 0xf1, 0x8e, 0, 0x8f, 0x96, 0xe7, 0xd2, 0x3b, 0x17 } };
    if (memcmp(&id, &unknown, sizeof(id)) && memcmp(&id, &own, sizeof(id))) {
        *out = 0;
        return 0x80000004; /* E_NOINTERFACE */
    }
    *out = &driver;
    return 0;
}

/* The function that Info.plist names, for the type of these drivers */
__attribute__((visibility("default"))) void *make_sound_driver(const void *allocator, CFTypeRef type)
{
    CFTypeRef own = CFUUIDGetConstantUUIDWithBytes(kCFAllocatorDefault, 0x44, 0x3a, 0xba, 0xb8, 0xe7, 0xb3, 0x49, 0x1a, 0xb9, 0x85,
                                                   0xbe, 0xb9, 0x18, 0x70, 0x30, 0xdb);
    char model[16] = { 0 };
    UInt64 size = sizeof(model);
    is_newer = sysctlbyname("hw.machine", model, &size, 0, 0) == 0 && !memcmp(model, "iPhone8,4", 10);
    has_hawking = dyld_get_program_sdk_version() >= 0x100000;
    return CFEqual(type, own) ? &driver : 0;
}
