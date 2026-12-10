//
//  AudioTapBridge.h
//  fastv
//
//  将 AVAudioNode.installTap 抛出的 Objective-C NSException 转为可捕获的 NSError，
//  避免音频设备切换或采样率竞态导致进程 SIGABRT。
//

#ifndef AudioTapBridge_h
#define AudioTapBridge_h

#import <AVFoundation/AVFoundation.h>
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSErrorDomain const FastVAudioTapErrorDomain;

@interface FastVAudioTapBridge : NSObject

+ (BOOL)installTapOnNode:(AVAudioNode *)node
                     bus:(AVAudioNodeBus)bus
              bufferSize:(AVAudioFrameCount)bufferSize
                  format:(nullable AVAudioFormat *)format
                   block:(AVAudioNodeTapBlock)tapBlock
                   error:(NSError * _Nullable * _Nullable)error;

@end

NS_ASSUME_NONNULL_END

#endif /* AudioTapBridge_h */
