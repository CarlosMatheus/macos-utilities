// HID++ 0x8040: independent overall brightness, not RGB color scaling.
// No onboard-profile, effect-mode, timer, or firmware writes are made here.
typedef struct { int feature, value, min, max, steps, caps; } Brightness;

static int validBrightness(int value) {
    return value == 0 || value == 12 || value == 25 || value == 50 || value == 100;
}
static int parseBrightness(const char *text) {
    size_t size = strlen(text);
    if (!size || size > 3 || strspn(text, "0123456789") != size) return -1;
    int value = atoi(text);
    return validBrightness(value) ? value : -1;
}

static const char *readBrightness(IOHIDDeviceRef device, int slot, Channel *ch, Brightness *b) {
    uint8_t lookup[] = {0x80,0x40,0};
    if (!call(device,ch,slot,0,0,lookup,3) && !call(device,ch,slot,0,0,lookup,3)) return "asleep";
    if (ch->length < 7 || !ch->reply[4] || ch->reply[6] != 0) return "brightness_unsupported";
    b->feature = ch->reply[4];
    if (!call(device,ch,slot,b->feature,0,NULL,0) || ch->length < 11) return "brightness_unavailable";
    b->max = (ch->reply[4]<<8) | ch->reply[5];
    b->steps = (ch->reply[10]<<8) | ch->reply[6];
    b->caps = ch->reply[7];
    b->min = (ch->reply[8]<<8) | ch->reply[9];
    // Only the range/capabilities verified on this 40B0 keyboard. Other
    // layouts may require separate illumination control, which we don't guess.
    if (b->min != 0 || b->max != 100 || b->steps != 5 || b->caps != 3) return "brightness_unsupported";
    if (!call(device,ch,slot,b->feature,0x10,NULL,0) || ch->length < 6) return "brightness_unavailable";
    b->value = (ch->reply[4]<<8) | ch->reply[5];
    return b->value < b->min || b->value > b->max ? "brightness_unavailable" : NULL;
}

static int controlBrightness(IOHIDDeviceRef device, int slot, Channel *ch, int requested) {
    if (requested != -1 && !validBrightness(requested)) return fail("invalid_brightness");
    Brightness b;
    const char *error = readBrightness(device,slot,ch,&b);
    if (error) return fail(error);
    int written = requested >= 0 && requested != b.value;
    if (written) {
        uint8_t value[] = {requested >> 8,requested};
        // No blind retry. A matching readback is authoritative if the setter's
        // acknowledgement was lost; any other outcome is unconfirmed.
        call(device,ch,slot,b.feature,0x20,value,2);
        if (!call(device,ch,slot,b.feature,0x10,NULL,0) || ch->length < 6) return fail("brightness_unconfirmed");
        b.value = (ch->reply[4]<<8) | ch->reply[5];
        if (b.value != requested) return fail("brightness_unconfirmed");
    }
    printf("{\"ok\":true,\"action\":\"brightness\",\"brightnessVerified\":true,\"written\":%s,"
           "\"brightness\":{\"value\":%d,\"min\":%d,\"max\":%d,\"steps\":%d}}\n",
           written ? "true" : "false", b.value,b.min,b.max,b.steps);
    return 0;
}
