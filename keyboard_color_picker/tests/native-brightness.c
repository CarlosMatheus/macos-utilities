// No hardware: test the real brightness implementation with a mock transport.
#include <assert.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
typedef void *IOHIDDeviceRef;
typedef struct { uint8_t reply[64]; int length; } Channel;
static int value, writes, fault, reads;
static const char *lastError;
static int fail(const char *code) { lastError=code; return 1; }
static int call(IOHIDDeviceRef device, Channel *ch, int slot, int feature, int function, const uint8_t *params, size_t length) {
    (void)device; (void)slot;
    memset(ch->reply,0,sizeof(ch->reply)); ch->length=20;
    if (!feature) {
        assert(function==0 && length==3 && params[0]==0x80 && params[1]==0x40);
        if (fault==1) return 0;
        ch->reply[4]=fault==2?0:16; ch->reply[6]=fault==3?1:0;
    } else {
        assert(feature==16); // Never calls RGB, profile, or firmware features.
        if(function==0) {
            uint8_t info[]={0,100,5,3,0,0,0}; memcpy(ch->reply+4,info,sizeof(info));
            if(fault==4)ch->length=7;
            if(fault==5)ch->reply[5]=255;
            if(fault==6)ch->reply[7]=7;
            if(fault==7)ch->reply[10]=1;
        } else if(function==0x10) {
            reads++;
            if(fault==8 || (fault==9 && writes))return 0;
            ch->reply[4]=value>>8;ch->reply[5]=value;
            if(fault==10)ch->length=5;
        } else if(function==0x20) {
            assert(length==2); writes++;
            if(fault!=11)value=(params[0]<<8)|params[1];
            if(fault==12)return 0; // lost ACK, successful authoritative readback
        } else assert(0);
    }
    return 1;
}
#include "../native/brightness.h"
static void reset(void) { value=100;writes=fault=reads=0;lastError=NULL; }
int main(void) {
    Channel ch={0};
    int levels[]={0,12,25,50,100};
    for(int i=0;i<5;i++) { char text[4];snprintf(text,sizeof(text),"%d",levels[i]);assert(parseBrightness(text)==levels[i]); }
    const char *bad[]={"","-1","101","256","12.5","true"," 50","50%","37","9999"};
    for(unsigned i=0;i<sizeof(bad)/sizeof(*bad);i++)assert(parseBrightness(bad[i])==-1);
    reset(); assert(controlBrightness(NULL,1,&ch,-1)==0 && writes==0 && value==100);
    assert(controlBrightness(NULL,1,&ch,100)==0 && writes==0);
    for(int i=0;i<5;i++) { assert(controlBrightness(NULL,1,&ch,levels[i])==0 && value==levels[i]); }
    assert(writes==5);
    reset(); assert(controlBrightness(NULL,1,&ch,37)==1 && !writes && !reads);
    assert(!strcmp(lastError,"invalid_brightness"));
    for(int f=1;f<=10;f++) {
        reset(); fault=f;
        assert(controlBrightness(NULL,1,&ch,50)==1);
        assert(writes==(f==9?1:0));
    }
    reset();fault=11;
    assert(controlBrightness(NULL,1,&ch,50)==1 && writes==1 && !strcmp(lastError,"brightness_unconfirmed"));
    reset();fault=12;
    assert(controlBrightness(NULL,1,&ch,50)==0 && value==50 && writes==1);
    reset();value=500;
    assert(controlBrightness(NULL,1,&ch,50)==1 && !writes);
    puts("Native brightness safety tests passed");
}
