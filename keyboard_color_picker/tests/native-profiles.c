// No HID access: exercise the real onboard-save implementation against memory.
#include <assert.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
typedef void *IOHIDDeviceRef;
typedef struct { uint8_t reply[64]; int length; double timeout; } Channel;
static uint8_t memory[6][255], factory[255], staged[256], descriptor[16];
static int cursor, destination, mode, active, commits, writes, fault, faultUsed;
static const char *lastError;
static char backupName[1024];
static int fail(const char *code) { lastError = code; return 1; }
static int call(IOHIDDeviceRef device, Channel *ch, int slot, int feature,
                int function, const uint8_t *params, size_t length) {
    (void)device; (void)slot; (void)length;
    memset(ch->reply, 0, sizeof(ch->reply)); ch->length = 20;
    if (feature == 0) { ch->reply[4] = params[0] == 0x81 ? 17 : 8; return 1; }
    if (feature == 8) {
        if (function == 0x70) {
            const uint8_t *p = active == 257 ? factory : memory[active];
            ch->reply[7] = p[29]; ch->reply[8] = p[28];
            ch->reply[9] = p[31]; ch->reply[10] = p[30];
            if (fault == 0x170 && commits) ch->reply[8] ^= 1;
            if (fault == 0x171) return 0;
        }
        return 1;
    }
    assert(feature == 17);
    if (function == 0) memcpy(ch->reply+4, descriptor, 16);
    else if (function == 0x20) ch->reply[4] = mode;
    else if (function == 0x40) { ch->reply[4] = active >> 8; ch->reply[5] = active; }
    else if (function == 0x10) mode = params[0];
    else if (function == 0x30) {
        if (fault == 0x30) return 0;
        active = (params[0] << 8) | params[1];
    } else if (function == 0x50) {
        int sector = (params[0] << 8) | params[1], offset = (params[2] << 8) | params[3];
        assert(offset >= 0 && offset <= 239);
        assert(sector == 257 || (sector >= 0 && sector < 6));
        memcpy(ch->reply+4, (sector == 257 ? factory : memory[sector])+offset, 16);
        if (fault == 0x50 && commits && sector == 1) ch->reply[4] ^= 1;
    } else {
        assert(access(backupName, F_OK) == 0); // backup MUST precede every write
        writes++;
        if (function == fault && !faultUsed && function != 0x80) { faultUsed = 1; return 0; }
        if (function == 0x60) {
            destination = (params[0] << 8) | params[1]; cursor = 0;
            assert(destination >= 0 && destination < 6);
            assert(params[2] == 0 && params[3] == 0 && params[4] == 0 && params[5] == 255);
        } else if (function == 0x70) {
            assert(cursor <= 240); memcpy(staged+cursor, params, 16); cursor += 16;
        } else if (function == 0x80) {
            assert(cursor == 256); memcpy(memory[destination], staged, 255); commits++;
            if (fault == 0x80) return 0; // acknowledgement lost AFTER commit
        } else assert(0);
    }
    return 1;
}
#include "../native/onboard.h"

static void reset(const char *folder, int n) {
    const uint8_t d[16] = {1,5,1,1,1,12,6,0,255,10,4};
    memcpy(descriptor, d, 16); memset(memory, 255, sizeof(memory));
    mode = 1; active = 257; commits = writes = fault = faultUsed = 0; lastError = NULL;
    snprintf(backupName, sizeof(backupName), "%s/backup-%d.json", folder, n);
}
int main(int argc, char **argv) {
    assert(argc == 3 && strlen(argv[1]) == 510);
    for (int i = 0; i < 255; i++) { unsigned b; assert(sscanf(argv[1]+2*i, "%2x", &b) == 1); factory[i] = b; }
    assert(profileCRC((const uint8_t *)"123456789", 9) == 0x29b1);
    assert(knownFactoryProfile(factory));
    Channel ch = {0}; uint32_t rgb;
    uint8_t changed[255]; memcpy(changed, factory, 255);
    assert(setProfileColor(changed, 0xd4c2c1) && validCRC(changed));
    assert(savedProfileColor(changed, &rgb) && rgb == 0xd4c2c1);
    for (int i = 0; i < 255; i++) if ((i < 208 || i >= 252) && i < 253) assert(changed[i] == factory[i]);
    changed[50] ^= 1; assert(!validCRC(changed));
    changed[252] = 1; assert(!setProfileColor(changed, 0xffffff));

    reset(argv[2], 1);
    assert(saveColor(NULL, 1, &ch, 0xd4c2c1, backupName) == 0);
    assert(commits == 2 && active == 1 && mode == 1 && directorySector(memory[0]) == 1);
    assert(savedProfileColor(memory[1], &rgb) && rgb == 0xd4c2c1);
    for (int i = 2; i < 6; i++) assert(blankSector(memory[i]));
    int oldWrites = writes;
    assert(saveColor(NULL, 1, &ch, 0xd4c2c1, "/invalid/no-backup") == 0);
    assert(writes == oldWrites); // identical saves never wear flash or need backup
    snprintf(backupName, sizeof(backupName), "%s/update.json", argv[2]);
    memory[1][160] = 'X'; updateCRC(memory[1]); // preserve a customized profile name
    assert(saveColor(NULL, 1, &ch, 0xffffff, backupName) == 0);
    assert(commits == 3 && memory[1][160] == 'X'); // only profile, not directory

    reset(argv[2], 2); descriptor[1] = 9;
    assert(saveColor(NULL, 1, &ch, 0xffffff, backupName) == 1 && !writes);
    assert(!strcmp(lastError, "profile_unsupported"));
    reset(argv[2], 3);
    assert(saveColor(NULL, 1, &ch, 0xffffff, "/nonexistent-keyboard-test/backup") == 1 && !writes);
    assert(!strcmp(lastError, "backup"));
    reset(argv[2], 4); memory[0][0] = 0;
    assert(saveColor(NULL, 1, &ch, 0xffffff, backupName) == 1 && !writes);
    assert(!strcmp(lastError, "profile_invalid"));
    reset(argv[2], 5); fault = 0x70;
    assert(saveColor(NULL, 1, &ch, 0xffffff, backupName) == 1 && commits == 0 && writes == 2);
    assert(!strcmp(lastError, "save_unconfirmed") && blankSector(memory[0]));
    reset(argv[2], 6); fault = 0x80;
    assert(saveColor(NULL, 1, &ch, 0xffffff, backupName) == 0 && commits == 2);
    reset(argv[2], 7); fault = 0x50;
    assert(saveColor(NULL, 1, &ch, 0xffffff, backupName) == 1 && commits == 1 && blankSector(memory[0]));
    assert(!strcmp(lastError, "save_unconfirmed"));
    reset(argv[2], 8); fault = 0x30;
    assert(saveColor(NULL, 1, &ch, 0xffffff, backupName) == 1 && commits == 2);
    assert(!strcmp(lastError, "saved_not_active") && validCRC(memory[1]));
    reset(argv[2], 9);
    createDirectory(memory[0]); memcpy(memory[1], factory, 255); memory[1][252] = 1; updateCRC(memory[1]); active = 1;
    assert(saveColor(NULL, 1, &ch, 0xffffff, backupName) == 1 && !writes);
    assert(!strcmp(lastError, "profile_animation"));
    reset(argv[2], 10);
    LightingTimers timers = {60,600};
    assert(saveSettings(NULL, 1, &ch, 0xf7d3d3, backupName, &timers) == 0);
    assert(profileTimers(memory[1]).idle == 60 && profileTimers(memory[1]).off == 600);
    assert(validCRC(memory[1]));
    for (int i = 0; i < 253; i++) if ((i < 28 || i > 31) && (i < 208 || i >= 252)) assert(memory[1][i] == factory[i]);
    oldWrites = writes;
    assert(saveSettings(NULL, 1, &ch, 0xf7d3d3, NULL, &timers) == 0 && writes == oldWrites);
    snprintf(backupName, sizeof(backupName), "%s/timers-only.json", argv[2]);
    timers = (LightingTimers){120,900};
    uint8_t oldLighting[44]; memcpy(oldLighting, memory[1]+208, 44);
    assert(saveSettings(NULL, 1, &ch, 0xf7d3d3, backupName, &timers) == 0 && commits == 3);
    assert(!memcmp(oldLighting, memory[1]+208, 44));
    reset(argv[2], 11); timers = (LightingTimers){600,60};
    assert(saveSettings(NULL, 1, &ch, 0xffffff, backupName, &timers) == 1 && !writes);
    assert(!strcmp(lastError, "invalid_timers"));
    assert(!validTimers((LightingTimers){0,300}) && !validTimers((LightingTimers){15,3601}));
    assert(validTimers((LightingTimers){15,15}) && validTimers((LightingTimers){3600,3600}));
    reset(argv[2], 12); timers = (LightingTimers){60,600}; fault = 0x170;
    assert(saveSettings(NULL, 1, &ch, 0xffffff, backupName, &timers) == 1 && commits == 2);
    assert(!strcmp(lastError, "timers_not_active"));
    reset(argv[2], 13); fault = 0x171;
    assert(saveSettings(NULL, 1, &ch, 0xffffff, backupName, &timers) == 1 && !writes);
    assert(!strcmp(lastError, "timers_unavailable"));
    puts("Native profile safety tests passed");
    return 0;
}
