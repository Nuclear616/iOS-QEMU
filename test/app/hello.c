/* A test app for the IPA import: a blue screen that says it was installed, and a file in its Documents. It has no
 * header of Apple's, so it calls the Objective-C functions as a compiler would. */
typedef void *id; typedef void *SEL; typedef void *Class; typedef signed char BOOL;
typedef struct { float x, y, w, h; } CGRect;
extern id objc_getClass(const char *); extern SEL sel_registerName(const char *); extern id objc_msgSend(id, SEL, ...);
extern Class objc_allocateClassPair(Class, const char *, unsigned long); extern void objc_registerClassPair(Class);
extern BOOL class_addMethod(Class, SEL, void *, const char *);
extern id CFStringCreateWithCString(void *, const char *, unsigned); extern int UIApplicationMain(int, char **, id, id);
extern id NSHomeDirectory(void);
#define S(n) sel_registerName(n)
#define STR(s) CFStringCreateWithCString(0, s, 0x08000100)
typedef id (*M0)(id, SEL); typedef id (*M1)(id, SEL, id); typedef id (*MR)(id, SEL, CGRect); typedef void (*MI)(id, SEL, int);
typedef BOOL (*MW)(id, SEL, id, BOOL, unsigned, id *);
static void launched(id self, SEL cmd, id app) {
    CGRect all = {0, 0, 320, 480}, middle = {10, 180, 300, 60};
    id window = ((MR)objc_msgSend)(((M0)objc_msgSend)(objc_getClass("UIWindow"), S("alloc")), S("initWithFrame:"), all);
    ((M1)objc_msgSend)(window, S("setBackgroundColor:"), ((M0)objc_msgSend)(objc_getClass("UIColor"), S("blueColor")));
    id label = ((MR)objc_msgSend)(((M0)objc_msgSend)(objc_getClass("UILabel"), S("alloc")), S("initWithFrame:"), middle);
    ((M1)objc_msgSend)(label, S("setText:"), STR("Installed from an IPA file"));
    ((MI)objc_msgSend)(label, S("setTextAlignment:"), 1);
    ((M1)objc_msgSend)(window, S("addSubview:"), label);
    ((M0)objc_msgSend)(window, S("makeKeyAndVisible"));
    id file = ((M1)objc_msgSend)(NSHomeDirectory(), S("stringByAppendingPathComponent:"), STR("Documents/hello.txt"));
    ((MW)objc_msgSend)(STR("The app wrote this.\n"), S("writeToFile:atomically:encoding:error:"), file, 1, 4, 0);
}
int main(int argc, char **argv) {
    id pool = ((M0)objc_msgSend)(((M0)objc_msgSend)(objc_getClass("NSAutoreleasePool"), S("alloc")), S("init"));
    Class c = objc_allocateClassPair(objc_getClass("NSObject"), "TestDelegate", 0);
    class_addMethod(c, S("applicationDidFinishLaunching:"), launched, "v@:@");
    objc_registerClassPair(c);
    (void)pool;
    return UIApplicationMain(argc, argv, 0, STR("TestDelegate"));
}
