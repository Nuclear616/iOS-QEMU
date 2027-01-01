/*
 * Records 45 moving pictures as the Camera app of the iPhone 5 does, and checks that each has what iOS looks for, and that
 * the picture which comes back is the one that went in.
 */
#include <math.h>
#include <stdio.h>
#include "qemu/osdep.h"
#include "img_topaz_h264.h"

static void draw(uint8_t *y, uint8_t *uv, unsigned w, unsigned h, unsigned n)
{
    for (unsigned r = 0; r < h; r++) {
        for (unsigned c = 0; c < w; c++) {
            y[r * w + c] = 32 + (c * 120 / w + r * 60 / h + (((c + n * 8) / 64 + r / 64) & 1) * 20) % 190;
        }
    }
    for (unsigned r = 0; r < h / 2; r++) {
        for (unsigned c = 0; c < w / 2; c++) {
            uv[r * w + c * 2] = 90 + c * 60 / w;
            uv[r * w + c * 2 + 1] = 160 - r * 60 / h;
        }
    }
}

static double psnr(const uint8_t *a, const uint8_t *b, size_t n)
{
    double sum = 0;
    for (size_t i = 0; i < n; i++) {
        sum += (a[i] - b[i]) * (a[i] - b[i]);
    }
    return sum ? 10 * log10(255.0 * 255.0 * n / sum) : 99;
}

static int record(unsigned w, unsigned h)
{
    size_t size = w * h * 3 / 2, total = 0;
    uint8_t *in = g_malloc(size), *out = g_malloc(size);
    double worst = 99;
    TopazH264 *s = topaz_h264_new(w, h);
    gint64 start = g_get_monotonic_time();

    for (unsigned n = 0; n < 45; n++) {
        uint8_t *data;
        size_t length, count = 0;
        bool idr = false, sps = false, pps = false, other = false;

        draw(in, in + w * h, w, h, n);
        if (!topaz_h264_encode(s, in, in + w * h, w, 24, n == 0 || n == 20, &data, &length) ||
            !topaz_h264_picture(s, out, out + w * h, w)) {
            printf("%ux%u: picture %u was not made\n", w, h, n);
            return 1;
        }
        for (size_t i = 0; i + 4 < length; i++) {
            if (!memcmp(data + i, "\0\0\0\1", 4)) {
                unsigned type = data[i + 4] & 31;
                count++;
                idr |= type == 5, sps |= type == 7, pps |= type == 8, other |= type == 6;
            }
        }
        if (memcmp(data, "\0\0\0\1", 4) || !count || other || sps != (n == 0) || pps != (n == 0) ||
            (idr != true && (n == 0 || n == 20))) {
            printf("%ux%u: picture %u has the wrong parts (%zu, %d %d %d %d)\n", w, h, n, count, idr, sps, pps, other);
            return 1;
        }
        worst = MIN(worst, MIN(psnr(in, out, w * h), psnr(in + w * h, out + w * h, w * h / 2)));
        total += length;
        g_free(data);
    }
    topaz_h264_free(s);
    printf("%ux%u: 45 pictures, %zu KB, %.1f ms each, at least %.1f dB\n", w, h, total / 1024,
           (g_get_monotonic_time() - start) / 45000.0, worst);
    g_free(in);
    g_free(out);
    return worst < 28;
}

int main(void)
{
    return record(1280, 720) | record(1920, 1080) | record(640, 480) | (topaz_h264_new(641, 480) != NULL);
}
