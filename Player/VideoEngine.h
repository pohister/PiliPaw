#import <AppKit/AppKit.h>
#import <CoreImage/CoreImage.h>
NS_ASSUME_NONNULL_BEGIN

@class AVSampleBufferDisplayLayer;
@interface VideoEngine : NSObject
@property (nonatomic, readonly) NSView *view;
@property (nonatomic, readonly) AVSampleBufferDisplayLayer *videoLayer;
@property (nonatomic) CGSize pictureInPictureSize;
- (void)mirrorVideoToLayer:(nullable AVSampleBufferDisplayLayer *)layer;
@property (nonatomic) BOOL live;
@property (nonatomic) BOOL diagnostics;
@property (nonatomic, copy, nullable) void (^onUpdate)(NSDictionary<NSString *, id> *);
- (void)openVideo:(NSString *)video audio:(nullable NSString *)audio
            start:(double)start rate:(double)rate volume:(double)volume paused:(BOOL)paused;
- (void)setNumber:(double)value forOption:(NSString *)option;
- (void)setPaused:(BOOL)paused;
@property (nonatomic, readonly, getter=isResting) BOOL resting;
- (void)releasePausedMedia;
- (void)setLoopStart:(double)start end:(double)end;
- (void)seekTo:(double)position;
- (nullable CIImage *)currentImage;
- (void)enableVideo:(BOOL)enabled;
- (void)applyAnimeShader:(NSInteger)level;
- (void)close;
@end

NS_ASSUME_NONNULL_END
