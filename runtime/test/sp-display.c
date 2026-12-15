/* Silver Wine test helper (macOS): shows the main display's mode, switches its refresh rate for a
 * while and back, and prints where the mouse pointer is.
 *   cc -O1 -Wall -o sp-display sp-display.c -framework CoreGraphics -framework CoreFoundation
 *   sp-display modes                               the current mode and the modes of the same size
 *   sp-display cursor                              where the pointer is (points, from the top left)
 *   sp-display watch <seconds>                     the pointer twice a second
 *   sp-display toggle <hz> <before> <hold> <after> wait <before> s, switch to the same mode at <hz>,
 *                                                  hold it <hold> s, switch back, wait <after> s
 * "The same mode" is what winemac.drv compares apart from the rate: size in points and pixels, pixel
 * encoding and the valid, safe, stretched, interlaced and television flags. toggle takes such a mode
 * with the rate closest to <hz> (of two at one rate, the one whose other flags are the current
 * mode's too) and refuses when there is none within 1 Hz.
 * A mode set with CGDisplaySetDisplayMode lasts only as long as this program: if it dies, macOS goes
 * back to the mode chosen in System Settings. */
#include <CoreGraphics/CoreGraphics.h>
#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/graphics/IOGraphicsTypes.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/time.h>
#include <time.h>
#include <unistd.h>

#pragma clang diagnostic ignored "-Wdeprecated-declarations"   /* CGDisplayModeCopyPixelEncoding */

#define COMPARED_FLAGS (kDisplayModeValidFlag | kDisplayModeSafeFlag | kDisplayModeStretchedFlag | \
                        kDisplayModeInterlacedFlag | kDisplayModeTelevisionFlag)

static void stamp(void)
{
    struct timeval tv; struct tm tm; time_t t;
    gettimeofday(&tv, NULL);
    t = tv.tv_sec;
    localtime_r(&t, &tm);
    printf("%02d:%02d:%02d.%03d  ", tm.tm_hour, tm.tm_min, tm.tm_sec, (int)(tv.tv_usec / 1000));
}

static double rate_of(CGDisplayModeRef m)   /* 0 means 60, as in winemac.drv */
{
    double hz = CGDisplayModeGetRefreshRate(m);
    return hz ? hz : 60;
}

static void print_mode(const char *label, CGDisplayModeRef m)
{
    char encoding[64] = "?";
    CFStringRef s = CGDisplayModeCopyPixelEncoding(m);
    if (s)
    {
        CFStringGetCString(s, encoding, sizeof(encoding), kCFStringEncodingUTF8);
        CFRelease(s);
    }
    printf("%s %zu x %zu points, %zu x %zu pixels, %.2f Hz, ioflags 0x%x, encoding %s\n", label,
           CGDisplayModeGetWidth(m), CGDisplayModeGetHeight(m),
           CGDisplayModeGetPixelWidth(m), CGDisplayModeGetPixelHeight(m),
           CGDisplayModeGetRefreshRate(m), (unsigned)CGDisplayModeGetIOFlags(m), encoding);
}

static CFArrayRef all_modes(CGDirectDisplayID d)
{
    const void *keys[] = { kCGDisplayShowDuplicateLowResolutionModes };
    const void *vals[] = { kCFBooleanTrue };
    CFDictionaryRef opts = CFDictionaryCreate(NULL, keys, vals, 1, &kCFTypeDictionaryKeyCallBacks,
                                              &kCFTypeDictionaryValueCallBacks);
    CFArrayRef modes = CGDisplayCopyAllDisplayModes(d, opts);
    CFRelease(opts);
    return modes;
}

static int same_size(CGDisplayModeRef a, CGDisplayModeRef b)
{
    return CGDisplayModeGetWidth(a) == CGDisplayModeGetWidth(b) &&
           CGDisplayModeGetHeight(a) == CGDisplayModeGetHeight(b) &&
           CGDisplayModeGetPixelWidth(a) == CGDisplayModeGetPixelWidth(b) &&
           CGDisplayModeGetPixelHeight(a) == CGDisplayModeGetPixelHeight(b);
}

/* what winemac.drv's display_mode_matches_descriptor compares, apart from the refresh rate */
static int same_but_rate(CGDisplayModeRef a, CGDisplayModeRef b)
{
    CFStringRef ea, eb;
    int same;

    if (!same_size(a, b)) return 0;
    if ((CGDisplayModeGetIOFlags(a) ^ CGDisplayModeGetIOFlags(b)) & COMPARED_FLAGS) return 0;
    ea = CGDisplayModeCopyPixelEncoding(a);
    eb = CGDisplayModeCopyPixelEncoding(b);
    same = ea && eb && CFEqual(ea, eb);
    if (ea) CFRelease(ea);
    if (eb) CFRelease(eb);
    return same;
}

static void cursor(void)
{
    CGEventRef e = CGEventCreate(NULL);
    CGPoint p = CGEventGetLocation(e);
    CFRelease(e);
    stamp();
    printf("pointer %.1f,%.1f\n", p.x, p.y);
}

static void watch(double seconds)
{
    int i;
    for (i = 0; i < seconds * 2; i++) { cursor(); usleep(500000); }
}

int main(int argc, char **argv)
{
    CGDirectDisplayID d = CGMainDisplayID();
    CGDisplayModeRef cur = CGDisplayCopyDisplayMode(d);
    CFArrayRef modes;
    CFIndex i, n;

    setvbuf(stdout, NULL, _IOLBF, 0);
    if (!cur) { fprintf(stderr, "sp-display: no current display mode\n"); return 1; }
    if (argc > 1 && !strcmp(argv[1], "modes"))
    {
        modes = all_modes(d);
        n = modes ? CFArrayGetCount(modes) : 0;
        print_mode("current:", cur);
        for (i = 0; i < n; i++)
        {
            CGDisplayModeRef m = (CGDisplayModeRef)CFArrayGetValueAtIndex(modes, i);
            if (same_size(m, cur))
                print_mode(same_but_rate(m, cur) ? "same but the rate:" : "same size, other flags or encoding:", m);
        }
        return 0;
    }
    if (argc > 1 && !strcmp(argv[1], "cursor")) { cursor(); return 0; }
    if (argc > 2 && !strcmp(argv[1], "watch")) { watch(atof(argv[2])); return 0; }
    if (argc > 5 && !strcmp(argv[1], "toggle"))
    {
        double hz = atof(argv[2]), best = 1.0;   /* the closest rate, less than 1 Hz away */
        CGDisplayModeRef target = NULL, fin;
        CGError err;

        modes = all_modes(d);
        n = modes ? CFArrayGetCount(modes) : 0;
        for (i = 0; i < n; i++)
        {
            CGDisplayModeRef m = (CGDisplayModeRef)CFArrayGetValueAtIndex(modes, i);
            double off = fabs(rate_of(m) - hz);
            if (!same_but_rate(m, cur) || fabs(rate_of(m) - rate_of(cur)) < 0.1) continue;
            if (off < best || (target && off == best && CGDisplayModeGetIOFlags(m) == CGDisplayModeGetIOFlags(cur) &&
                               CGDisplayModeGetIOFlags(target) != CGDisplayModeGetIOFlags(cur)))
            {
                target = m;
                best = off;
            }
        }
        if (!target) { fprintf(stderr, "sp-display: no mode like the current one at %.0f Hz\n", hz); return 1; }
        stamp(); print_mode("start:", cur);
        watch(atof(argv[3]));
        err = CGDisplaySetDisplayMode(d, target, NULL);
        stamp(); printf("error %d, ", (int)err); print_mode("switched to:", target);
        if (err) return 1;
        watch(atof(argv[4]));
        err = CGDisplaySetDisplayMode(d, cur, NULL);
        stamp(); printf("switched back, error %d\n", (int)err);
        watch(atof(argv[5]));
        fin = CGDisplayCopyDisplayMode(d);
        stamp(); print_mode("end:", fin);
        return err ? 1 : 0;
    }
    fprintf(stderr, "usage: sp-display modes | cursor | watch <seconds> | toggle <hz> <before> <hold> <after>\n");
    return 2;
}
