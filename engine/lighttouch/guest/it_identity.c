/* Tells lockdownd the certificate of the device, which the YouTube app of iPhone OS 2 to iOS 5 signs in with.
 *
 * Apple gave a device its own while it got activated. lockdownd forgets one that didn't come this way whenever it
 * starts, so this runs after each start (see DeviceIdentity in the converter). */
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/types.h>
#include <sys/un.h>
#include <unistd.h>

#define CERTIFICATE "/usr/local/share/qemu/device-certificate.pem"

static const char *const paths[] = {"/var/run/lockdown.sock", "/var/run/lockdown/localcomm"};

static int open_lockdownd(void)
{
    unsigned i;
    for (i = 0; i < sizeof(paths) / sizeof(paths[0]); i++) {
        struct sockaddr_un address;
        int fd = socket(AF_UNIX, SOCK_STREAM, 0);
        memset(&address, 0, sizeof(address));
        address.sun_family = AF_UNIX;
        strcpy(address.sun_path, paths[i]);
        address.sun_len = sizeof(address);
        if (fd >= 0 && !connect(fd, (struct sockaddr *)&address, sizeof(address)))
            return fd;
        if (fd >= 0)
            close(fd);
    }
    return -1;
}

/* All of it, or 0 */
static int transfer(int fd, char *data, unsigned size, int writing)
{
    while (size) {
        long count = writing ? write(fd, data, size) : read(fd, data, size);
        if (count <= 0)
            return 0;
        data += count;
        size -= count;
    }
    return 1;
}

static void encode(const unsigned char *data, unsigned size, char *text)
{
    static const char digits[] = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    unsigned i;
    for (i = 0; i < size; i += 3) {
        unsigned left = size - i;
        unsigned bits = data[i] << 16 | (left > 1 ? data[i + 1] << 8 : 0) | (left > 2 ? data[i + 2] : 0);
        *text++ = digits[bits >> 18];
        *text++ = digits[bits >> 12 & 63];
        *text++ = left > 1 ? digits[bits >> 6 & 63] : '=';
        *text++ = left > 2 ? digits[bits & 63] : '=';
    }
    *text = 0;
}

/* Nothing called it, so it can't return. */
static void finish(const char *result, const char *detail)
{
    printf("it_identity: %s %s\n", result, detail);
    fflush(stdout);
    _exit(0);
}

int main(void)
{
    static unsigned char certificate[4096];
    static char text[8192], message[12288], answer[4096];
    unsigned char size[4];
    unsigned length;
    int i, fd, file = open(CERTIFICATE, O_RDONLY);
    long read_size = file < 0 ? -1 : read(file, certificate, sizeof(certificate));

    if (read_size <= 0)
        finish("no certificate", "");
    encode(certificate, read_size, text);
    strcpy(message, "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" "
                    "\"http://www.apple.com/DTDs/PropertyList-1.0.dtd\">\n<plist version=\"1.0\"><dict>"
                    "<key>Request</key><string>SetValue</string><key>Label</key><string>it_identity</string>"
                    "<key>Key</key><string>DeviceCertificate</string><key>Value</key><data>");
    strcat(message, text);
    strcat(message, "</data></dict></plist>");
    length = strlen(message);
    size[0] = length >> 24;
    size[1] = length >> 16;
    size[2] = length >> 8;
    size[3] = length;

    for (i = 0; i < 180; i++, sleep(1)) {
        if ((fd = open_lockdownd()) < 0)
            continue;
        if (transfer(fd, (char *)size, 4, 1) && transfer(fd, message, length, 1) && transfer(fd, (char *)size, 4, 0)) {
            length = (unsigned)size[0] << 24 | size[1] << 16 | size[2] << 8 | size[3];
            if (length >= sizeof(answer))
                length = sizeof(answer) - 1;
            if (transfer(fd, answer, length, 0)) {
                answer[length] = 0;
                finish(strstr(answer, "<key>Error</key>") ? "refused" : "set", answer);
            }
        }
        close(fd);
    }
    finish("lockdownd didn't answer", strerror(errno));
}
