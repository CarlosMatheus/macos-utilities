#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/hid/IOHIDManager.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/file.h>
#include <sys/stat.h>
#include <unistd.h>
#include <fcntl.h>

// Only Logitech's vendor-defined interface is opened, never keyboard input.
// Flash writes require an explicit --save request and a durable backup.
typedef struct {
    uint8_t buffer[64], reply[64], target, feature, function, sub;
    CFIndex length;
    int receiverQuery;
    double timeout;
} Channel;

static void received(void *context, IOReturn result, void *sender,
                     IOHIDReportType type, uint32_t reportID,
                     uint8_t *bytes, CFIndex length) {
    Channel *ch = context;
    if (result || length < 7 || length > 64 ||
        (bytes[0] != 0x10 && bytes[0] != 0x11) || bytes[1] != ch->target) return;
    int match;
    if (ch->receiverQuery) {
        match = (bytes[2] == 0x83 && bytes[3] == 0xb5 && bytes[4] == ch->sub) ||
                (bytes[2] == 0x8f && bytes[3] == 0x83 && bytes[4] == 0xb5);
    } else {
        match = (bytes[2] == ch->feature && bytes[3] == ch->function) ||
                (bytes[2] == 0xff && bytes[3] == ch->feature && bytes[4] == ch->function);
    }
    if (match) { memcpy(ch->reply, bytes, length); ch->length = length; }
}

static int transact(IOHIDDeviceRef device, Channel *ch, uint8_t *request, size_t length) {
    ch->length = 0;
    IOReturn result = IOHIDDeviceSetReport(device, kIOHIDReportTypeOutput,
                                         request[0], request, length);
    if (result) return 0;
    CFAbsoluteTime until = CFAbsoluteTimeGetCurrent() + (ch->timeout > 0 ? ch->timeout : 0.55);
    while (!ch->length && CFAbsoluteTimeGetCurrent() < until)
        CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.01, true);
    return ch->length && ch->reply[2] != (ch->receiverQuery ? 0x8f : 0xff);
}

static int pairing(IOHIDDeviceRef device, Channel *ch, int slot) {
    ch->receiverQuery = 1; ch->target = 0xff; ch->sub = 0x20 + slot - 1;
    uint8_t request[7] = {0x10, 0xff, 0x83, 0xb5, ch->sub, 0, 0};
    return transact(device, ch, request, sizeof(request));
}

static int call(IOHIDDeviceRef device, Channel *ch, int slot, int feature,
                int function, const uint8_t *params, size_t length) {
    static uint8_t sequence = 0;
    if (length > 16) return 0;
    ch->receiverQuery = 0; ch->target = slot; ch->feature = feature;
    ch->function = function | (sequence = sequence % 15 + 1);
    uint8_t request[20] = {0x11, slot, feature, ch->function};
    if (length) memcpy(request + 4, params, length);
    return transact(device, ch, request, sizeof(request));
}

static int openChannel(IOHIDDeviceRef device, Channel *ch) {
    memset(ch, 0, sizeof(*ch));
    if (IOHIDDeviceOpen(device, kIOHIDOptionsTypeNone)) return 0;
    IOHIDDeviceRegisterInputReportCallback(device, ch->buffer, sizeof(ch->buffer), received, ch);
    IOHIDDeviceScheduleWithRunLoop(device, CFRunLoopGetCurrent(), kCFRunLoopDefaultMode);
    return 1;
}

static void closeChannel(IOHIDDeviceRef device) {
    IOHIDDeviceUnscheduleFromRunLoop(device, CFRunLoopGetCurrent(), kCFRunLoopDefaultMode);
    IOHIDDeviceClose(device, kIOHIDOptionsTypeNone);
}

static int fail(const char *code) {
    printf("{\"ok\":false,\"code\":\"%s\"}\n", code);
    return 1;
}

#include "onboard.h"
#include "brightness.h"

static int run(IOHIDDeviceRef device, int slot, Channel *ch, int change, uint32_t rgb, const char *backup, const LightingTimers *timers) {
    if (change == 4 || change == 5) return controlBrightness(device, slot, ch, change == 4 ? -1 : (int)rgb);
    if (change == 2) return inspectProfiles(device, slot, ch);
    if (change == 3) return timers ? saveSettings(device, slot, ch, rgb, backup, timers) : saveColor(device, slot, ch, rgb, backup);
    uint8_t lookup[] = {0x80, 0x71, 0};
    if (!call(device, ch, slot, 0, 0, lookup, sizeof(lookup)) &&
        !call(device, ch, slot, 0, 0, lookup, sizeof(lookup))) return fail("asleep");
    int feature = ch->reply[4];
    if (!feature) return fail("unsupported");
    if (!change) {
        return probeProfiles(device, slot, ch);
    }

    uint8_t params[] = {0xff, 0xff, 0};
    if (!call(device, ch, slot, feature, 0, params, sizeof(params))) return fail("asleep");
    int zones = ch->reply[6], effects[8];
    if (!zones || zones > 8) return fail("unsupported");
    for (int z = 0; z < zones; z++) {
        params[0] = z; params[1] = 0xff;
        if (!call(device, ch, slot, feature, 0, params, 3) || ch->length < 9) return fail("asleep");
        int count = ch->reply[8];
        if (count > 32) return fail("unsupported");
        effects[z] = -1;
        for (int e = 0; e < count; e++) {
            params[1] = e;
            if (!call(device, ch, slot, feature, 0, params, 3) || ch->length < 8) return fail("asleep");
            if (ch->reply[6] == 0 && ch->reply[7] == 1) { effects[z] = e; break; }
        }
        if (effects[z] < 0) return fail("unsupported");
    }
    uint8_t getControl = 0;
    if (!call(device, ch, slot, feature, 0x50, &getControl, 1)) return fail("asleep");
    int oldControl = ch->reply[5];
    uint8_t control[] = {1, 3, 4};
    int ok = call(device, ch, slot, feature, 0x50, control, sizeof(control));
    for (int z = 0; ok && z < zones; z++) {
        uint8_t color[13] = {z, effects[z], rgb >> 16, rgb >> 8, rgb,
                             0, 0, 0, 0, 0, 0, 0, 1};
        ok = call(device, ch, slot, feature, 0x10, color, sizeof(color));
    }
    if (ok) ok = call(device, ch, slot, feature, 0x50, &getControl, 1) && ch->reply[5] == 3;
    if (!ok) {
        if (!oldControl) {
            uint8_t release[] = {1, 0, 0};
            call(device, ch, slot, feature, 0x50, release, sizeof(release));
        }
        return fail("unconfirmed");
    }
    printf("{\"ok\":true,\"device\":\"PRO X TKL\",\"hex\":\"#%06X\",\"action\":\"color\"}\n", rgb);
    return 0;
}

int main(int argc, char **argv) {
    int change = argc == 3 && strcmp(argv[1], "--color") == 0;
    int brightness = -1;
    if (argc == 2 && !strcmp(argv[1], "--get-brightness")) change = 4;
    if (argc == 3 && !strcmp(argv[1], "--brightness")) {
        brightness = parseBrightness(argv[2]);
        if (brightness < 0) return fail("invalid_brightness");
        change = 5;
    }
    if (argc == 2 && strcmp(argv[1], "--inspect") == 0) change = 2;
    if (argc == 5 && strcmp(argv[1], "--save") == 0 && strcmp(argv[3], "--backup") == 0) change = 3;
    LightingTimers timers, *requestedTimers = NULL;
    if (argc == 8 && !strcmp(argv[1], "--save") && !strcmp(argv[3], "--backup") && !strcmp(argv[5], "--timers")) {
        for (int i = 6; i <= 7; i++)
            if (!strlen(argv[i]) || strlen(argv[i]) > 4 || strspn(argv[i], "0123456789") != strlen(argv[i])) return fail("invalid_timers");
        timers = (LightingTimers){atoi(argv[6]), atoi(argv[7])};
        if (!validTimers(timers)) return fail("invalid_timers");
        requestedTimers = &timers;
        change = 3;
    }
    uint32_t rgb = 0;
    if (change == 1 || change == 3) {
        if (strlen(argv[2]) != 6 || strspn(argv[2], "0123456789abcdefABCDEF") != 6) return fail("invalid");
        rgb = (uint32_t)strtoul(argv[2], NULL, 16);
    } else if (change == 5) rgb = brightness;
    else if (change != 2 && change != 4 && (argc != 2 || strcmp(argv[1], "--probe"))) return fail("invalid");

    char lockPath[128];
    snprintf(lockPath, sizeof(lockPath), "/tmp/keyboard-color-%u.lock", getuid());
    int lock = open(lockPath, O_RDWR | O_CREAT | O_NOFOLLOW, 0600);
    struct stat info;
    if (lock < 0 || fstat(lock, &info) || info.st_uid != getuid() ||
        !S_ISREG(info.st_mode) || flock(lock, LOCK_EX | LOCK_NB)) return fail("busy");

    IOHIDManagerRef manager = IOHIDManagerCreate(NULL, 0);
    int nums[] = {0x046d, 0xc547, 0xff00};
    CFNumberRef values[3];
    const void *keys[] = {CFSTR(kIOHIDVendorIDKey), CFSTR(kIOHIDProductIDKey), CFSTR(kIOHIDPrimaryUsagePageKey)};
    for (int i = 0; i < 3; i++) values[i] = CFNumberCreate(NULL, kCFNumberIntType, nums + i);
    CFDictionaryRef match = CFDictionaryCreate(NULL, keys, (const void **)values, 3,
        &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    IOHIDManagerSetDeviceMatching(manager, match);
    CFSetRef devices = IOHIDManagerCopyDevices(manager);
    CFIndex count = devices ? CFSetGetCount(devices) : 0;
    IOHIDDeviceRef *list = calloc(count ? count : 1, sizeof(*list));
    if (count) CFSetGetValues(devices, (const void **)list);
    IOHIDDeviceRef target = NULL;
    int targetSlot = 0, matches = 0, denied = 0;
    Channel channel;
    for (CFIndex i = 0; i < count; i++) {
        if (!openChannel(list[i], &channel)) { denied++; continue; }
        for (int slot = 1; slot <= 6; slot++) {
            if (pairing(list[i], &channel, slot) && channel.length >= 12 &&
                channel.reply[7] == 0x40 && channel.reply[8] == 0xb0 &&
                (channel.reply[11] & 15) == 1) {
                target = list[i]; targetSlot = slot; matches++;
            }
        }
        closeChannel(list[i]);
    }
    int result;
    if (matches > 1) result = fail("ambiguous");
    else if (!target) result = fail(denied ? "access" : "disconnected");
    else if (!openChannel(target, &channel)) result = fail("access");
    else {
        result = run(target, targetSlot, &channel, change, rgb, change == 3 ? argv[4] : NULL, requestedTimers);
        closeChannel(target);
    }
    free(list);
    if (devices) CFRelease(devices);
    CFRelease(match);
    for (int i = 0; i < 3; i++) CFRelease(values[i]);
    CFRelease(manager);
    close(lock);
    return result;
}
