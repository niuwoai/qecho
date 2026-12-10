//
//  AudioTapBridge.m
//  fastv
//

#import "AudioTapBridge.h"

NSErrorDomain const FastVAudioTapErrorDomain = @"im.qecho.capture.audioTap";

@implementation FastVAudioTapBridge

+ (BOOL)installTapOnNode:(AVAudioNode *)node
                     bus:(AVAudioNodeBus)bus
              bufferSize:(AVAudioFrameCount)bufferSize
                  format:(nullable AVAudioFormat *)format
                   block:(AVAudioNodeTapBlock)tapBlock
                   error:(NSError * _Nullable * _Nullable)error {
    @try {
        [node installTapOnBus:bus bufferSize:bufferSize format:format block:tapBlock];
        return YES;
    } @catch (NSException *exception) {
        if (error != NULL) {
            NSMutableDictionary<NSErrorUserInfoKey, id> *userInfo = [NSMutableDictionary dictionary];
            NSString *reason = exception.reason.length > 0 ? exception.reason : exception.name;
            userInfo[NSLocalizedDescriptionKey] = [NSString stringWithFormat:@"%@: %@", exception.name, reason];
            if (exception.reason.length > 0) {
                userInfo[NSLocalizedFailureReasonErrorKey] = exception.reason;
            }
            *error = [NSError errorWithDomain:FastVAudioTapErrorDomain code:-1 userInfo:userInfo];
        }
        return NO;
    }
}

@end
