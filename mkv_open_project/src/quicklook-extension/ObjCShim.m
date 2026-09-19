#import "ObjCShim.h"

NSString * _Nullable MKVCatchException(void (NS_NOESCAPE ^block)(void)) {
    @try {
        block();
        return nil;
    } @catch (NSException *ex) {
        return [NSString stringWithFormat:@"%@: %@", ex.name, ex.reason ?: @"?"];
    }
}

AVSampleBufferAudioRenderer * _Nullable MKVMakeAudioRenderer(void) {
    @try {
        return [[AVSampleBufferAudioRenderer alloc] init];
    } @catch (NSException *ex) {
        return nil;
    }
}
