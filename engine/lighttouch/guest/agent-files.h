/* The app's file browser, for a device whose data only it can read: the iPhone 5 encrypts it. it_agent.c includes this
 * and runs `it_agent --files <command> ...` for it, as a process of its own, so that long work does not stop the agent.
 *
 *   list <folder>            each item: "<kind> <mode> <owner> <group> <size> <changed> <name>\0", and for a link,
 *   item <path>              which has the kind l, "<destination>\0"
 *   real <path>              the path without links in it
 *   mkdir <mode> <path>
 *   chmod <mode> <path>
 *   rename <path> <path>
 *   remove <path>            a folder with everything in it
 *   space <path>             the free bytes there
 *   install <ipa file>       through the device's own installer
 *   uninstall <bundle ID>
 *
 * It ends with 0, or prints what went wrong and ends with 1. */
#include <dirent.h>
#include <limits.h>
#include <sys/mount.h>

static int files_failed(const char *path)
{
    printf("%s: %s\n", path, strerror(errno));
    return 1;
}

static int files_print(const char *path, const char *name)
{
    struct stat info;
    char target[PATH_MAX];
    if (lstat(path, &info)) return files_failed(path);
    printf("%c %o %u %u %lld %ld %s%c",
           S_ISDIR(info.st_mode) ? 'd' : S_ISLNK(info.st_mode) ? 'l' : S_ISREG(info.st_mode) ? 'f' : 'o',
           info.st_mode & 07777, info.st_uid, info.st_gid, (long long)info.st_size, (long)info.st_mtime, name, 0);
    if (S_ISLNK(info.st_mode)) {
        long length = readlink(path, target, sizeof(target) - 1);
        target[length < 0 ? 0 : length] = 0;
        printf("%s%c", target, 0);
    }
    return 0;
}

static int files_list(const char *folder)
{
    char path[PATH_MAX];
    struct dirent *entry;
    DIR *directory = opendir(folder);
    if (!directory) return files_failed(folder);
    while ((entry = readdir(directory))) {
        if (!strcmp(entry->d_name, ".") || !strcmp(entry->d_name, "..")) continue;
        if (snprintf(path, sizeof(path), "%s/%s", strcmp(folder, "/") ? folder : "", entry->d_name) < (int)sizeof(path))
            files_print(path, entry->d_name);
    }
    closedir(directory);
    return 0;
}

static int files_remove(const char *path)
{
    struct stat info;
    if (lstat(path, &info)) return errno == ENOENT ? 0 : files_failed(path);
    if (S_ISDIR(info.st_mode)) {
        char inside[PATH_MAX];
        struct dirent *entry;
        DIR *directory = opendir(path);
        if (!directory) return files_failed(path);
        while ((entry = readdir(directory))) {
            if (!strcmp(entry->d_name, ".") || !strcmp(entry->d_name, "..")) continue;
            if (snprintf(inside, sizeof(inside), "%s/%s", path, entry->d_name) >= (int)sizeof(inside)) {
                errno = ENAMETOOLONG;
                closedir(directory);
                return files_failed(path);
            }
            if (files_remove(inside)) {
                closedir(directory);
                return 1;
            }
        }
        closedir(directory);
        return rmdir(path) ? files_failed(path) : 0;
    }
    return unlink(path) ? files_failed(path) : 0;
}

/* MobileInstallation is the installer up to iOS 7, and forwards to the new one after that. It calls this with
 * "Status" and "PercentComplete" now and then, and with "Error" if it fails. */
static void files_installed(void *information, void *unused)
{
    (void)unused;
    void *core = dlopen("/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation", 2);
    void (*show)(void *) = core ? dlsym(core, "CFShow") : 0;
    if (show && information) show(information);
}

static int files_app(const char *function, const char *argument, int isPath)
{
    void *core = dlopen("/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation", 2);
    void *installation = dlopen(
        "/System/Library/PrivateFrameworks/MobileInstallation.framework/MobileInstallation", 2);
    void *(*string)(void *, const char *, unsigned) = core ? dlsym(core, "CFStringCreateWithCString") : 0;
    int (*perform)(void *, void *, void *, void *) = installation ? dlsym(installation, function) : 0;
    if (!string || !perform) {
        printf("This version has no %s.\n", function);
        return 1;
    }
    if (isPath && access(argument, R_OK)) return files_failed(argument);
    int error = perform(string(0, argument, 0x08000100), 0, (void *)files_installed, 0);
    if (error) printf("%s ended with %#x\n", function, error);
    return error ? 1 : 0;
}

static int files_main(int count, char **arguments)
{
    const char *command = count > 0 ? arguments[0] : "", *first = count > 1 ? arguments[1] : 0;
    const char *second = count > 2 ? arguments[2] : 0;
    int result = 1;
    /* What it prints goes to a pipe. */
    if (!first) {
        printf("There is no command %s.\n", command);
    } else if (!strcmp(command, "list")) {
        result = files_list(first);
    } else if (!strcmp(command, "item")) {
        const char *name = strrchr(first, '/');
        result = files_print(first, name && name[1] ? name + 1 : first);
    } else if (!strcmp(command, "real")) {
        char path[PATH_MAX];
        if (realpath(first, path)) {
            printf("%s", path);
            result = 0;
        } else {
            files_failed(first);
        }
    } else if (!strcmp(command, "mkdir") && second) {
        result = mkdir(second, 0755) || chmod(second, strtol(first, 0, 8)) ? files_failed(second) : 0;
    } else if (!strcmp(command, "chmod") && second) {
        result = chmod(second, strtol(first, 0, 8)) ? files_failed(second) : 0;
    } else if (!strcmp(command, "rename") && second) {
        result = rename(first, second) ? files_failed(first) : 0;
    } else if (!strcmp(command, "remove")) {
        result = files_remove(first);
    } else if (!strcmp(command, "space")) {
        struct statfs info;
        if (statfs(first, &info)) {
            files_failed(first);
        } else {
            printf("%llu", (unsigned long long)info.f_bavail * info.f_bsize);
            result = 0;
        }
    } else if (!strcmp(command, "install")) {
        result = files_app("MobileInstallationInstall", first, 1);
    } else if (!strcmp(command, "uninstall")) {
        result = files_app("MobileInstallationUninstall", first, 0);
    } else {
        printf("There is no command %s.\n", command);
    }
    fflush(stdout);
    return result;
}
