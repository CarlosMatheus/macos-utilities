// HID++ 0x8100 onboard profiles. Never write ROM, macros, or firmware.
// See docs/HARDWARE.md for the transaction, backup schema, and wire functions.
// A failed save can occur after flash changed; there is no automatic rollback.
#include "profile-format.h"
#include <fcntl.h>
#include <unistd.h>

static int profileFeature(IOHIDDeviceRef device, int slot, Channel *ch) {
    uint8_t lookup[] = {0x81, 0x00, 0};
    if (!call(device, ch, slot, 0, 0, lookup, 3) &&
        !call(device, ch, slot, 0, 0, lookup, 3)) return -1;
    return ch->reply[4];
}

static int readSector(IOHIDDeviceRef device, int slot, Channel *ch, int feature,
                      int sector, int size, uint8_t *data) {
    if (size < 16 || size > 4096) return 0;
    for (int offset = 0; offset < size;) {
        int start = offset + 16 > size ? size - 16 : offset;
        uint8_t params[] = {sector >> 8, sector, start >> 8, start};
        if (!call(device, ch, slot, feature, 0x50, params, 4) || ch->length != 20) return 0;
        memcpy(data + start, ch->reply + 4, 16);
        offset = start + 16;
    }
    return 1;
}

static void printHex(const uint8_t *bytes, int size) {
    for (int i = 0; i < size; i++) printf("%02x", bytes[i]);
}

static int inspectProfiles(IOHIDDeviceRef device, int slot, Channel *ch) {
    int feature = profileFeature(device, slot, ch);
    if (feature < 0) return fail("asleep");
    if (!feature) return fail("profile_unsupported");
    if (!call(device, ch, slot, feature, 0x00, NULL, 0) || ch->length != 20) return fail("asleep");
    uint8_t desc[16]; memcpy(desc, ch->reply + 4, 16);
    int size = (desc[7] << 8) | desc[8];
    if (size < 16 || size > 4096) return fail("profile_unsupported");
    if (!call(device, ch, slot, feature, 0x20, NULL, 0)) return fail("asleep");
    int mode = ch->reply[4];
    if (!call(device, ch, slot, feature, 0x40, NULL, 0)) return fail("asleep");
    int active = (ch->reply[4] << 8) | ch->reply[5];
    uint8_t directory[4096], profile[4096];
    if (!readSector(device, slot, ch, feature, 0, size, directory)) return fail("profile_read");
    printf("{\"ok\":true,\"feature\":%d,\"descriptor\":\"", feature); printHex(desc, 16);
    printf("\",\"mode\":%d,\"active\":%d,\"size\":%d,\"directory\":\"", mode, active, size);
    printHex(directory, size);
    printf("\",\"profiles\":[");
    int first = 1;
    for (int i = 0; i < desc[6] + 2 && i < 10; i++) {
        int sector = i < desc[6] ? i : 0x100 + i - desc[6];
        if (!readSector(device, slot, ch, feature, sector, size, profile)) continue;
        printf("%s{\"sector\":%d,\"data\":\"", first ? "" : ",", sector);
        first = 0; printHex(profile, size); printf("\"}");
    }
    printf("]}\n");
    return 0;
}

typedef struct {
    int feature, sector, mode, active, initialize;
    uint8_t descriptor[16], directory[PROFILE_SIZE], original[PROFILE_SIZE], source[PROFILE_SIZE];
} ProfileSnapshot;

static const char *loadProfile(IOHIDDeviceRef device, int slot, Channel *ch, ProfileSnapshot *p) {
    memset(p, 0, sizeof(*p));
    p->feature = profileFeature(device, slot, ch);
    if (p->feature < 0) return "asleep";
    if (!p->feature) return "profile_unsupported";
    if (!call(device, ch, slot, p->feature, 0, NULL, 0) || ch->length != 20) return "asleep";
    memcpy(p->descriptor, ch->reply + 4, 16);
    if (!supportedDescriptor(p->descriptor)) return "profile_unsupported";
    if (!call(device, ch, slot, p->feature, 0x20, NULL, 0)) return "asleep";
    p->mode = ch->reply[4];
    if (!call(device, ch, slot, p->feature, 0x40, NULL, 0)) return "asleep";
    p->active = (ch->reply[4] << 8) | ch->reply[5];
    if (!readSector(device, slot, ch, p->feature, 0, PROFILE_SIZE, p->directory)) return "profile_read";
    p->initialize = blankSector(p->directory);
    p->sector = p->initialize ? 1 : directorySector(p->directory);
    if (!p->sector || (p->mode != 1 && p->mode != 2) ||
        (p->active != p->sector && p->active != 0x101)) return "profile_invalid";
    if (!readSector(device, slot, ch, p->feature, p->sector, PROFILE_SIZE, p->original)) return "profile_read";
    if (p->initialize && blankSector(p->original)) {
        if (!readSector(device, slot, ch, p->feature, 0x101, PROFILE_SIZE, p->source)) return "profile_read";
        if (!knownFactoryProfile(p->source)) return "profile_unsupported";
    } else {
        if (!validCRC(p->original)) return "profile_invalid";
        memcpy(p->source, p->original, PROFILE_SIZE);
    }
    return NULL;
}

static void fileHex(FILE *file, const uint8_t *bytes, int size) {
    for (int i = 0; i < size; i++) fprintf(file, "%02x", bytes[i]);
}

static int backupProfile(const char *filename, const ProfileSnapshot *p) {
    // Refuse overwrites and symlinks. A complete, flushed backup is mandatory
    // before the first flash operation. This JSON is also usable for recovery.
    int fd = open(filename, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0600);
    if (fd < 0) return 0;
    FILE *file = fdopen(fd, "w");
    if (!file) { close(fd); return 0; }
    fprintf(file, "{\"version\":1,\"device\":\"PRO X TKL\",\"wpid\":\"40B0\",\"size\":255,\"sector\":%d,\"mode\":%d,\"active\":%d,\"descriptor\":\"", p->sector, p->mode, p->active);
    fileHex(file, p->descriptor, 16);
    fprintf(file, "\",\"directory\":\""); fileHex(file, p->directory, PROFILE_SIZE);
    fprintf(file, "\",\"profile\":\""); fileHex(file, p->original, PROFILE_SIZE);
    fprintf(file, "\",\"source\":\""); fileHex(file, p->source, PROFILE_SIZE);
    fprintf(file, "\"}\n");
    int ok = !ferror(file) && fflush(file) == 0 && fsync(fd) == 0;
    if (fclose(file)) ok = 0;
    return ok;
}

static int sectorEquals(IOHIDDeviceRef device, int slot, Channel *ch, int feature,
                         int sector, const uint8_t *expected) {
    uint8_t actual[PROFILE_SIZE];
    return readSector(device, slot, ch, feature, sector, PROFILE_SIZE, actual) &&
        !memcmp(actual, expected, PROFILE_SIZE);
}

static int writeSector(IOHIDDeviceRef device, int slot, Channel *ch, int feature,
                        int sector, const uint8_t *data) {
    if (sector < 0 || sector > 5 || !validCRC(data)) return 0;
    uint8_t start[] = {0,sector,0,0,0,PROFILE_SIZE};
    if (!call(device, ch, slot, feature, 0x60, start, 6)) return 0;
    for (int offset = 0; offset < PROFILE_SIZE; offset += 16) {
        uint8_t chunk[16]; memset(chunk, 0xff, sizeof(chunk));
        int count = PROFILE_SIZE-offset < 16 ? PROFILE_SIZE-offset : 16;
        memcpy(chunk, data+offset, count);
        // A failed acknowledgement is not blindly retried: 0x70 advances the
        // device's write cursor and replaying a chunk could corrupt the sector.
        if (!call(device, ch, slot, feature, 0x70, chunk, 16)) return 0;
    }
    ch->timeout = 3;
    int committed = call(device, ch, slot, feature, 0x80, NULL, 0);
    ch->timeout = 0;
    // Readback is authoritative even if the commit acknowledgement was lost.
    int verified = sectorEquals(device, slot, ch, feature, sector, data);
    (void)committed;
    return verified;
}

static int activateProfile(IOHIDDeviceRef device, int slot, Channel *ch, const ProfileSnapshot *p) {
    uint8_t mode = 1, address[] = {0,p->sector};
    if (!call(device, ch, slot, p->feature, 0x10, &mode, 1) ||
        !call(device, ch, slot, p->feature, 0x30, address, 2)) return 0;
    uint8_t lookup[] = {0x80,0x71,0};
    if (!call(device, ch, slot, 0, 0, lookup, 3) || !ch->reply[4]) return 0;
    int rgbFeature = ch->reply[4];
    uint8_t release[] = {1,0,0}, query = 0;
    if (!call(device, ch, slot, rgbFeature, 0x50, release, 3) ||
        !call(device, ch, slot, rgbFeature, 0x50, &query, 1) || ch->reply[5] != 0) return 0;
    if (!call(device, ch, slot, p->feature, 0x20, NULL, 0) || ch->reply[4] != 1) return 0;
    return call(device, ch, slot, p->feature, 0x40, NULL, 0) &&
        ((ch->reply[4] << 8) | ch->reply[5]) == p->sector;
}

static int readActiveTimers(IOHIDDeviceRef device, int slot, Channel *ch, LightingTimers *timers) {
    uint8_t lookup[] = {0x80,0x71,0}, query = 0;
    if (!call(device, ch, slot, 0, 0, lookup, 3) || !ch->reply[4]) return 0;
    int feature = ch->reply[4];
    // 0x8071 / 0x70, subfunction 0 is GET only. Offsets 3–6 are
    // big-endian seconds; the onboard profile stores these little-endian.
    if (!call(device, ch, slot, feature, 0x70, &query, 1) || ch->length < 11) return 0;
    *timers = (LightingTimers){(ch->reply[7] << 8) | ch->reply[8], (ch->reply[9] << 8) | ch->reply[10]};
    return 1;
}

static int saveSettings(IOHIDDeviceRef device, int slot, Channel *ch, uint32_t rgb,
                         const char *backup, const LightingTimers *timers) {
    if (timers && !validTimers(*timers)) return fail("invalid_timers");
    ProfileSnapshot p;
    const char *error = loadProfile(device, slot, ch, &p);
    if (error) return fail(error);
    uint8_t desired[PROFILE_SIZE], directory[PROFILE_SIZE];
    memcpy(desired, p.source, PROFILE_SIZE);
    memcpy(directory, p.directory, PROFILE_SIZE);
    if (!setProfileColor(desired, rgb)) return fail("profile_animation");
    if (timers) {
        LightingTimers active;
        if (!readActiveTimers(device, slot, ch, &active)) return fail("timers_unavailable");
        if (!setProfileTimers(desired, *timers)) return fail("invalid_timers");
    }
    if (p.initialize) createDirectory(directory);
    int writeProfile = memcmp(desired, p.original, PROFILE_SIZE) != 0;
    int writeDirectory = memcmp(directory, p.directory, PROFILE_SIZE) != 0;
    if (writeProfile || writeDirectory) {
        if (!backup || !backupProfile(backup, &p)) return fail("backup");
        // Re-check the original bytes after backup to detect competing apps.
        if (!sectorEquals(device, slot, ch, p.feature, 0, p.directory) ||
            !sectorEquals(device, slot, ch, p.feature, p.sector, p.original)) return fail("profile_changed");
        if (writeProfile && !writeSector(device, slot, ch, p.feature, p.sector, desired)) return fail("save_unconfirmed");
        // Initialize the directory LAST so an interrupted first save cannot
        // point at an incomplete profile. Existing directory bytes stay intact.
        if (writeDirectory && !writeSector(device, slot, ch, p.feature, 0, directory)) return fail("save_unconfirmed");
    }
    if (!sectorEquals(device, slot, ch, p.feature, 0, directory) ||
        !sectorEquals(device, slot, ch, p.feature, p.sector, desired)) return fail("save_unconfirmed");
    if (!activateProfile(device, slot, ch, &p)) return fail("saved_not_active");
    LightingTimers stored = profileTimers(desired), active;
    int timersVerified = readActiveTimers(device, slot, ch, &active) &&
        active.idle == stored.idle && active.off == stored.off;
    if (timers && !timersVerified) return fail("timers_not_active");
    printf("{\"ok\":true,\"device\":\"PRO X TKL\",\"hex\":\"#%06X\",\"action\":\"save\",\"persisted\":true,\"verified\":true,\"written\":%s,\"sector\":%d",
           rgb, writeProfile || writeDirectory ? "true" : "false", p.sector);
    printf(",\"timers\":{\"idleSeconds\":%d,\"offSeconds\":%d},\"timersVerified\":%s}\n",
           stored.idle, stored.off, timersVerified ? "true" : "false");
    return 0;
}

static int saveColor(IOHIDDeviceRef device, int slot, Channel *ch, uint32_t rgb, const char *backup) {
    return saveSettings(device, slot, ch, rgb, backup, NULL);
}

static int probeProfiles(IOHIDDeviceRef device, int slot, Channel *ch) {
    ProfileSnapshot p;
    const char *error = loadProfile(device, slot, ch, &p);
    uint32_t rgb;
    printf("{\"ok\":true,\"device\":\"PRO X TKL\",\"action\":\"probe\",\"canSave\":%s", error ? "false" : "true");
    if (error) printf(",\"saveCode\":\"%s\"", error);
    if (!error && !p.initialize && savedProfileColor(p.original, &rgb))
        printf(",\"savedHex\":\"#%06X\"", rgb);
    if (!error) {
        LightingTimers stored = profileTimers(p.source), active;
        int verified = readActiveTimers(device, slot, ch, &active) && active.idle == stored.idle && active.off == stored.off;
        printf(",\"timers\":{\"idleSeconds\":%d,\"offSeconds\":%d},\"timersVerified\":%s",
               stored.idle, stored.off, verified ? "true" : "false");
    }
    puts("}");
    return 0;
}
