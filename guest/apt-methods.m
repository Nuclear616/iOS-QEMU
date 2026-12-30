/*
 * APT's helpers for Cydia on 64-bit iOS: http, https and gpgv, depending on the name that this gets started with.
 *
 * Cydia 1.1.30 has APT 1.4 built in, but not these: it expects them in /usr/lib/apt/methods, from a package that only has
 * them for 32-bit processors. APT writes requests to their input, and they answer on their output, with a number and a
 * list of fields each time. This downloads with iOS's own library, so it knows the certificates and proxies that iOS does.
 * build-ios64-tools.yml builds this.
 */
#import <CFNetwork/CFNetwork.h>
#import <CommonCrypto/CommonDigest.h>
#import <Foundation/Foundation.h>
#import <dirent.h>
#import <spawn.h>
#import <sys/stat.h>
#import <sys/sysctl.h>
#import <sys/wait.h>

typedef NSDictionary<NSString *, NSString *> Request;
static const CFTimeInterval patience = 30;

/* Every text goes in as one line. */
static NSString *line(NSString *text) {
    return [[text componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet] componentsJoinedByString:@" "];
}

static void answer(NSString *head, Request *request, NSString *fields) {
    NSString *uri = request ? [NSString stringWithFormat:@"URI: %@\n", request[@"URI"]] : @"";
    NSData *data = [[NSString stringWithFormat:@"%@\n%@%@\n", head, uri, fields] dataUsingEncoding:NSUTF8StringEncoding];
    fwrite(data.bytes, 1, data.length, stdout);
    fflush(stdout);
}

static void fail(Request *request, NSString *message, NSString *reason) {
    answer(@"400 URI Failure", request, [NSString stringWithFormat:@"Message: %@\n%@", line(message),
        reason ? [NSString stringWithFormat:@"FailReason: %@\n", reason] : @""]);
}

/* The next message, or nil at the end */
static NSArray *receive(void) {
    NSMutableDictionary *fields = NSMutableDictionary.dictionary;
    NSString *head = nil;
    char *text = NULL;
    size_t size = 0;
    ssize_t length;
    while ((length = getline(&text, &size, stdin)) > 0) {
        NSString *one = [[NSString alloc] initWithBytes:text length:length encoding:NSUTF8StringEncoding]
            ?: [[NSString alloc] initWithBytes:text length:length encoding:NSISOLatin1StringEncoding];
        one = [one stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if (!one.length) {
            if (head) break;
            continue;
        }
        if (!head) { head = one; continue; }
        NSRange colon = [one rangeOfString:@":"];
        if (colon.length)
            fields[[one substringToIndex:colon.location]] =
                [[one substringFromIndex:colon.location + 1] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    }
    free(text);
    return head ? @[head, fields] : nil;
}

// MARK: Downloads

typedef struct {
    CC_MD5_CTX md5;
    CC_SHA1_CTX sha1;
    CC_SHA256_CTX sha256;
    CC_SHA512_CTX sha512;
    unsigned long long size;
} Hashes;

static NSString *hex(const unsigned char *bytes, int count) {
    NSMutableString *text = NSMutableString.string;
    for (int i = 0; i < count; i++) [text appendFormat:@"%02x", bytes[i]];
    return text;
}

static NSString *finish(Hashes *hashes) {
    unsigned char md5[CC_MD5_DIGEST_LENGTH], sha1[CC_SHA1_DIGEST_LENGTH], sha256[CC_SHA256_DIGEST_LENGTH],
        sha512[CC_SHA512_DIGEST_LENGTH];
    CC_MD5_Final(md5, &hashes->md5);
    CC_SHA1_Final(sha1, &hashes->sha1);
    CC_SHA256_Final(sha256, &hashes->sha256);
    CC_SHA512_Final(sha512, &hashes->sha512);
    return [NSString stringWithFormat:@"MD5-Hash: %1$@\nMD5Sum-Hash: %1$@\nSHA1-Hash: %2$@\nSHA256-Hash: %3$@\n"
        "SHA512-Hash: %4$@\nChecksum-FileSize-Hash: %5$llu\n", hex(md5, sizeof md5), hex(sha1, sizeof sha1),
        hex(sha256, sizeof sha256), hex(sha512, sizeof sha512), hashes->size];
}

static NSString *systemValue(const char *name) {
    char value[128] = "";
    size_t size = sizeof value - 1;
    return sysctlbyname(name, value, &size, NULL, 0) ? @"" : @(value);
}

static void happened(CFReadStreamRef stream, CFStreamEventType type, void *info) { CFRunLoopStop(CFRunLoopGetCurrent()); }

/* Waits until there is something to read. False if that takes too long. */
static bool waitFor(CFReadStreamRef stream) {
    CFAbsoluteTime end = CFAbsoluteTimeGetCurrent() + patience;
    while (!CFReadStreamHasBytesAvailable(stream)) {
        CFStreamStatus status = CFReadStreamGetStatus(stream);
        if (status == kCFStreamStatusAtEnd || status == kCFStreamStatusError || status == kCFStreamStatusClosed) break;
        if (CFAbsoluteTimeGetCurrent() > end) return false;
        CFRunLoopRunInMode(kCFRunLoopDefaultMode, 1, true);
    }
    return true;
}

static NSString *header(CFHTTPMessageRef response, NSString *name) {
    return CFBridgingRelease(CFHTTPMessageCopyHeaderFieldValue(response, (__bridge CFStringRef)name));
}

static void download(Request *request, CFReadStreamRef stream, NSURL *url) {
    static unsigned char buffer[1 << 16];
    CFStreamClientContext context = {0};
    CFReadStreamSetClient(stream, kCFStreamEventHasBytesAvailable | kCFStreamEventErrorOccurred | kCFStreamEventEndEncountered,
                          happened, &context);
    CFReadStreamScheduleWithRunLoop(stream, CFRunLoopGetCurrent(), kCFRunLoopDefaultMode);
    bool isInTime = CFReadStreamOpen(stream) && waitFor(stream);
    CFHTTPMessageRef response = (CFHTTPMessageRef)CFReadStreamCopyProperty(stream, kCFStreamPropertyHTTPResponseHeader);
    if (!isInTime || !response) {
        NSError *error = CFBridgingRelease(CFReadStreamCopyError(stream));
        fail(request, isInTime && error ? error.localizedDescription : [url.host ?: @"The server" stringByAppendingString:@" does not answer"],
             isInTime ? @"ConnectionRefused" : @"Timeout");
        if (response) CFRelease(response);
        return;
    }

    long status = CFHTTPMessageGetResponseStatusCode(response);
    NSString *reason = CFBridgingRelease(CFHTTPMessageCopyResponseStatusLine(response));
    NSString *length = header(response, @"Content-Length"), *changed = header(response, @"Last-Modified");
    CFRelease(response);
    NSString *path = request[@"Filename"], *last = changed ? [NSString stringWithFormat:@"Last-Modified: %@\n", line(changed)] : @"";
    if (status == 304) {
        answer(@"201 URI Done", request, [NSString stringWithFormat:@"Filename: %@\n%@IMS-Hit: true\n", path, last]);
        return;
    }
    if (status != 200) {
        NSRange space = [reason rangeOfString:@" "];
        fail(request, space.length ? [reason substringFromIndex:space.location + 1] : [NSString stringWithFormat:@"%ld", status],
             [NSString stringWithFormat:@"HttpError%ld", status]);
        return;
    }

    unlink(path.fileSystemRepresentation);
    FILE *file = fopen(path.fileSystemRepresentation, "wb");
    if (!file) return fail(request, [NSString stringWithFormat:@"%@ can't be written: %s", path, strerror(errno)], nil);
    answer(@"200 URI Start", request, [NSString stringWithFormat:@"%@%@",
        length.longLongValue > 0 ? [NSString stringWithFormat:@"Size: %lld\n", length.longLongValue] : @"", last]);
    Hashes hashes = {0};
    CC_MD5_Init(&hashes.md5);
    CC_SHA1_Init(&hashes.sha1);
    CC_SHA256_Init(&hashes.sha256);
    CC_SHA512_Init(&hashes.sha512);
    CFIndex count = 0;
    bool isWritten = true;
    while ((isInTime = waitFor(stream)) && (count = CFReadStreamRead(stream, buffer, sizeof buffer)) > 0) {
        CC_MD5_Update(&hashes.md5, buffer, (CC_LONG)count);
        CC_SHA1_Update(&hashes.sha1, buffer, (CC_LONG)count);
        CC_SHA256_Update(&hashes.sha256, buffer, (CC_LONG)count);
        CC_SHA512_Update(&hashes.sha512, buffer, (CC_LONG)count);
        hashes.size += count;
        if (!(isWritten = fwrite(buffer, 1, count, file) == (size_t)count)) break;
        fflush(file); // APT looks at the size of the file to show how far this is.
    }
    isWritten = !fclose(file) && isWritten;
    if (!isWritten) return fail(request, [NSString stringWithFormat:@"%@ can't be written: %s", path, strerror(errno)], nil);
    if (!isInTime || count < 0 || (length && hashes.size != strtoull(length.UTF8String, NULL, 10)))
        return fail(request, @"The connection broke off", isInTime ? @"ConnectionReset" : @"Timeout");
    answer(@"201 URI Done", request, [NSString stringWithFormat:@"Filename: %@\nSize: %llu\n%@%@", path, hashes.size, last, finish(&hashes)]);
}

static void acquire(Request *request) {
    // A connection stays open for the next request as long as the last stream that used it does.
    static CFReadStreamRef previous;
    NSURL *url = [NSURL URLWithString:request[@"URI"]] ?: [NSURL URLWithString:[request[@"URI"]
        stringByAddingPercentEncodingWithAllowedCharacters:NSCharacterSet.URLFragmentAllowedCharacterSet]];
    if (!url.host || !request[@"Filename"]) return fail(request, @"This address can't be used", nil);
    CFHTTPMessageRef message = CFHTTPMessageCreateRequest(NULL, CFSTR("GET"), (__bridge CFURLRef)url, kCFHTTPVersion1_1);
    NSMutableDictionary *headers = [@{
        // What Saurik's says, as some sources only answer to that
        @"User-Agent": @"Telesphoreo APT-HTTP/1.0.592", @"X-Machine": systemValue("hw.machine"),
        @"X-Firmware": ([NSDictionary dictionaryWithContentsOfFile:@"/System/Library/CoreServices/SystemVersion.plist"][@"ProductVersion"] ?: @""),
        @"Cache-Control": @"max-age=0", @"Accept-Encoding": @"identity"
    } mutableCopy];
    if (request[@"Last-Modified"]) headers[@"If-Modified-Since"] = request[@"Last-Modified"];
    [headers enumerateKeysAndObjectsUsingBlock:^(NSString *name, NSString *value, BOOL *stop) {
        CFHTTPMessageSetHeaderFieldValue(message, (__bridge CFStringRef)name, (__bridge CFStringRef)value);
    }];
    CFReadStreamRef stream = CFReadStreamCreateForHTTPRequest(NULL, message);
    CFRelease(message);
    CFReadStreamSetProperty(stream, kCFStreamPropertyHTTPShouldAutoredirect, kCFBooleanTrue);
    CFReadStreamSetProperty(stream, kCFStreamPropertyHTTPAttemptPersistentConnection, kCFBooleanTrue);
    CFDictionaryRef proxies = CFNetworkCopySystemProxySettings();
    if (proxies) {
        CFReadStreamSetProperty(stream, kCFStreamPropertyHTTPProxy, proxies);
        CFRelease(proxies);
    }
    download(request, stream, url);
    CFReadStreamSetClient(stream, kCFStreamEventNone, NULL, NULL);
    if (previous) {
        CFReadStreamClose(previous);
        CFRelease(previous);
    }
    previous = stream;
}

// MARK: Signatures

static void addKeys(NSMutableArray *arguments) {
    NSString *folder = @"/etc/apt/trusted.gpg.d";
    NSMutableArray *paths = [@[@"/etc/apt/trusted.gpg"] mutableCopy];
    for (NSString *name in [NSFileManager.defaultManager contentsOfDirectoryAtPath:folder error:nil])
        if ([name hasSuffix:@".gpg"]) [paths addObject:[folder stringByAppendingPathComponent:name]];
    for (NSString *path in paths) {
        struct stat about;
        if (!stat(path.fileSystemRepresentation, &about) && about.st_size) [arguments addObjectsFromArray:@[@"--keyring", path]];
    }
}

/* What gpgv says about the file, or nil if it can't be started */
static NSString *check(NSArray<NSString *> *arguments) {
    int ends[2];
    if (pipe(ends)) return nil;
    posix_spawn_file_actions_t actions;
    posix_spawn_file_actions_init(&actions);
    posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0);
    posix_spawn_file_actions_addopen(&actions, 2, "/dev/null", O_WRONLY, 0);
    posix_spawn_file_actions_adddup2(&actions, ends[1], 1);
    posix_spawn_file_actions_addclose(&actions, ends[0]);
    posix_spawn_file_actions_addclose(&actions, ends[1]);
    char *list[arguments.count + 1];
    for (NSUInteger i = 0; i < arguments.count; i++) list[i] = (char *)arguments[i].fileSystemRepresentation;
    list[arguments.count] = NULL;
    extern char **environ;
    pid_t process;
    int error = posix_spawn(&process, list[0], &actions, NULL, list, environ);
    posix_spawn_file_actions_destroy(&actions);
    close(ends[1]);
    NSMutableData *said = NSMutableData.data;
    char part[4096];
    ssize_t count;
    while (!error && (count = read(ends[0], part, sizeof part)) > 0) [said appendBytes:part length:count];
    close(ends[0]);
    if (error) return nil;
    waitpid(process, NULL, 0);
    return [[NSString alloc] initWithData:said encoding:NSISOLatin1StringEncoding];
}

static void verify(Request *request) {
    NSString *signature = [request[@"URI"] substringFromIndex:[request[@"URI"] rangeOfString:@":"].location + 1];
    signature = signature.stringByRemovingPercentEncoding ?: signature;
    NSString *path = request[@"Filename"], *signer = request[@"Signed-By"];
    answer(@"200 URI Start", request, @"");
    NSMutableArray *arguments = [@[@"/usr/bin/gpgv", @"--homedir", @"/var/empty", @"--ignore-time-conflict", @"--status-fd", @"1"] mutableCopy];
    if ([signer hasPrefix:@"/"]) [arguments addObjectsFromArray:@[@"--keyring", signer]];
    else addKeys(arguments);
    [arguments addObject:signature];
    // InRelease has its signature in it.
    if (![signature isEqualToString:path]) [arguments addObject:path];
    NSString *said = check(arguments);
    if (!said) return fail(request, @"gpgv can't be started", nil);

    NSMutableArray<NSString *> *good = NSMutableArray.array, *bad = NSMutableArray.array, *unknown = NSMutableArray.array;
    NSMutableSet *fingerprints = NSMutableSet.set;
    for (NSString *one in [said componentsSeparatedByString:@"\n"]) {
        if (![one hasPrefix:@"[GNUPG:] "]) continue;
        NSString *status = [one substringFromIndex:9], *kind = [status componentsSeparatedByString:@" "].firstObject;
        if ([kind isEqualToString:@"GOODSIG"]) [good addObject:status];
        else if ([kind isEqualToString:@"NO_PUBKEY"]) [unknown addObject:status];
        else if ([@[@"BADSIG", @"EXPSIG", @"EXPKEYSIG", @"REVKEYSIG", @"NODATA"] containsObject:kind]) [bad addObject:status];
        else if ([kind isEqualToString:@"VALIDSIG"]) {
            [fingerprints addObject:[status componentsSeparatedByString:@" "][1]];
            [fingerprints addObject:[status componentsSeparatedByString:@" "].lastObject];
        }
    }
    bool isRightKey = !signer.length || [signer hasPrefix:@"/"];
    for (NSString *key in [signer componentsSeparatedByString:@","])
        isRightKey = isRightKey || [fingerprints containsObject:[key stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@" !"]]];
    if (!good.count || bad.count || !fingerprints.count || !isRightKey) {
        NSString *message = bad.count ? [@"The following signatures were invalid: " stringByAppendingString:[bad componentsJoinedByString:@", "]]
            : unknown.count ? [@"The following signatures couldn't be verified because the public key is not available: "
                stringByAppendingString:[unknown componentsJoinedByString:@", "]]
            : good.count ? @"This is signed with another key than the source says" : @"There is no valid signature";
        return fail(request, message, nil);
    }
    answer(@"201 URI Done", request, [NSString stringWithFormat:@"Filename: %@\nGPGVOutput:\n %@\n", path,
        [[good arrayByAddingObjectsFromArray:unknown] componentsJoinedByString:@"\n "]]);
}

int main(int count, char **arguments) {
    signal(SIGPIPE, SIG_DFL);
    bool isCheck = count > 0 && [@(arguments[0]).lastPathComponent isEqualToString:@"gpgv"];
    answer(@"100 Capabilities", nil, [NSString stringWithFormat:@"Version: 1.2\n%@", isCheck ? @"Single-Instance: true\n" : @""]);
    for (;;) @autoreleasepool {
        NSArray *message = receive();
        if (!message) return 0;
        if (![message[0] hasPrefix:@"600"] || !message[1][@"URI"]) continue;
        if (isCheck) verify(message[1]);
        else acquire(message[1]);
    }
}
