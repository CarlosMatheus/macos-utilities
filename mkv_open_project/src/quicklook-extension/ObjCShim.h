#import <Foundation/Foundation.h>
#import <AVFoundation/AVFoundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Runs `block`, catching any Objective-C exception (Swift cannot).
/// Returns nil on success, or the exception description on failure.
NSString * _Nullable MKVCatchException(void (NS_NOESCAPE ^block)(void));

/// -[AVSampleBufferAudioRenderer init] returns nil when the process cannot
/// reach CoreAudio (e.g. some sandboxes). Swift imports the initializer as
/// non-failable and crashes on first use, so create it in ObjC where nil is
/// representable.
AVSampleBufferAudioRenderer * _Nullable MKVMakeAudioRenderer(void);

NS_ASSUME_NONNULL_END
