#ifndef KEYBOARD_PROFILE_FORMAT_H
#define KEYBOARD_PROFILE_FORMAT_H
#include <stdint.h>
#include <string.h>

// Restricted to the 40B0 keyboard layout observed on this device. Other
// firmware/layouts must be reviewed, not silently interpreted as mouse profiles.
// Byte layout and endianness are documented in docs/HARDWARE.md. Transformations
// preserve all bytes except lighting, explicitly requested timers, and CRC.
#define PROFILE_SIZE 255
#define LIGHTING_START 208
#define LIGHTING_LENGTH 44
typedef struct { int idle, off; } LightingTimers;
static LightingTimers profileTimers(const uint8_t *data) {
    return (LightingTimers){data[28] | (data[29] << 8), data[30] | (data[31] << 8)};
}
static int validTimers(LightingTimers timers) {
    // Positive, bounded delays only. "Never" semantics have not been verified
    // on this firmware, so do not offer an untested zero/sentinel value.
    return timers.idle >= 15 && timers.idle <= 3600 &&
           timers.off >= timers.idle && timers.off <= 3600;
}
static int supportedDescriptor(const uint8_t *d) {
    const uint8_t expected[] = {1,5,1,1,1,12,6,0,255,10,4};
    return memcmp(d, expected, sizeof(expected)) == 0;
}
static uint16_t profileCRC(const uint8_t *data, int size) {
    uint16_t crc = 0xffff;
    for (int i = 0; i < size; i++) {
        crc ^= (uint16_t)data[i] << 8;
        for (int b = 0; b < 8; b++) crc = (crc << 1) ^ ((crc & 0x8000) ? 0x1021 : 0);
    }
    return crc;
}
static void updateCRC(uint8_t *data) {
    uint16_t crc = profileCRC(data, PROFILE_SIZE - 2);
    data[PROFILE_SIZE - 2] = crc >> 8;
    data[PROFILE_SIZE - 1] = crc;
}
static int setProfileTimers(uint8_t *data, LightingTimers timers) {
    if (!validTimers(timers)) return 0;
    data[28] = timers.idle; data[29] = timers.idle >> 8;
    data[30] = timers.off; data[31] = timers.off >> 8;
    updateCRC(data);
    return 1;
}
static int validCRC(const uint8_t *data) {
    return profileCRC(data, PROFILE_SIZE - 2) ==
        ((data[PROFILE_SIZE - 2] << 8) | data[PROFILE_SIZE - 1]);
}
static int blankSector(const uint8_t *data) {
    for (int i = 0; i < PROFILE_SIZE; i++) if (data[i] != 0xff) return 0;
    return 1;
}
static int directorySector(const uint8_t *data) {
    int sector = (data[0] << 8) | data[1];
    if (!validCRC(data) || sector < 1 || sector > 5 || data[2] != 1 ||
        data[4] != 0xff || data[5] != 0xff) return 0;
    return sector;
}
static void createDirectory(uint8_t *data) {
    memset(data, 0xff, PROFILE_SIZE);
    const uint8_t entry[] = {0,1,1,0,0xff,0xff,0,0};
    memcpy(data, entry, sizeof(entry));
    updateCRC(data);
}
static int knownFactoryProfile(const uint8_t *data) {
    // Factory ROM has no CRC. Sanity-check the twelve original F-key bindings,
    // four known static-color records, and disabled custom-animation selector.
    for (int i = 0; i < 12; i++) {
        const uint8_t binding[] = {0x80,2,0,(uint8_t)(0x3a+i)};
        if (memcmp(data + 32 + i*4, binding, 4)) return 0;
    }
    for (int i = 0; i < 4; i++) if (data[LIGHTING_START+i*11] != 1) return 0;
    return data[0] == 1 && data[252] == 0 && data[253] == 255 && data[254] == 255;
}
static int setProfileColor(uint8_t *data, uint32_t rgb) {
    // Do not silently disable someone else's custom animation.
    if (data[252] != 0) return 0;
    for (int i = 0; i < 4; i++) {
        uint8_t *effect = data + LIGHTING_START + i*11;
        memset(effect, 0, 11);
        effect[0] = 1; // Static effect ID, not the RGB_EFFECTS effect index.
        effect[1] = rgb >> 16; effect[2] = rgb >> 8; effect[3] = rgb;
    }
    updateCRC(data);
    return 1;
}
static int savedProfileColor(const uint8_t *data, uint32_t *rgb) {
    if (!validCRC(data) || data[252] != 0) return 0;
    uint32_t color = (data[209] << 16) | (data[210] << 8) | data[211];
    uint8_t expected[PROFILE_SIZE]; memcpy(expected, data, PROFILE_SIZE);
    if (!setProfileColor(expected, color) || memcmp(data, expected, PROFILE_SIZE)) return 0;
    *rgb = color;
    return 1;
}
#endif
