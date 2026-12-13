#define GL_SILENCE_DEPRECATION
#import "VideoEngine.h"
#import <AVFoundation/AVFoundation.h>
#import <CoreVideo/CoreVideo.h>
#import <OpenGL/OpenGL.h>
#import <OpenGL/gl3.h>
#import <mpv/client.h>
#import <mpv/render_gl.h>
#import <dlfcn.h>
#import <stdatomic.h>
#if SCROLL_CHECK
#import <libproc.h>
#endif

@interface VideoSurface : NSView
@property (nonatomic, readonly) AVSampleBufferDisplayLayer *videoLayer;
@property (nonatomic) CGSize pictureInPictureSize;
@end
@implementation VideoSurface
- (instancetype)initWithFrame:(NSRect)frame {
    if ((self = [super initWithFrame:frame])) {
        self.wantsLayer = YES;
        self.layer.backgroundColor = NSColor.blackColor.CGColor;
        // The video needs independent render bounds while AVKit hosts its
        // contents. Never resize the SwiftUI backing view to the PiP size.
        _videoLayer = [AVSampleBufferDisplayLayer layer];
        _videoLayer.videoGravity = AVLayerVideoGravityResizeAspect;
        _videoLayer.frame = self.bounds;
        [self.layer addSublayer:_videoLayer];
    }
    return self;
}
- (void)layout {
    [super layout];
    [self layoutVideo];
}
- (void)setPictureInPictureSize:(CGSize)size {
    _pictureInPictureSize = size;
    [self layoutVideo];
}
- (void)layoutVideo {
    if (_videoLayer.superlayer != self.layer) return;
    CGRect frame = self.bounds;
    if (CGRectIsEmpty(frame)) return;
    CGSize render = _pictureInPictureSize;
    if (render.width > 0 && render.height > 0) {
        // AVKit draws the bounds in the floating panel, but uses the frame
        // in the source window as its return target. Exclude letterboxing.
        frame = AVMakeRectWithAspectRatioInsideRect(render, frame);
    } else { render = frame.size; }
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _videoLayer.bounds = (CGRect){CGPointZero,render};
    _videoLayer.position = CGPointMake(CGRectGetMidX(frame), CGRectGetMidY(frame));
    _videoLayer.affineTransform = CGAffineTransformMakeScale(frame.size.width / render.width, frame.size.height / render.height);
    [CATransaction commit];
}
- (NSView *)hitTest:(NSPoint)point { return nil; }
@end

static void *getProc(void *opaque, const char *name) {
    return dlsym(RTLD_DEFAULT, name);
}

static double number(mpv_handle *player, const char *name) {
    double value = 0;
    mpv_get_property(player, name, MPV_FORMAT_DOUBLE, &value);
    return value;
}

static BOOL flag(mpv_handle *player, const char *name) {
    int value = 0;
    mpv_get_property(player, name, MPV_FORMAT_FLAG, &value);
    return value != 0;
}

static NSString *stringValue(mpv_handle *player, const char *name) {
    char *value = mpv_get_property_string(player, name);
    if (!value) return @"";
    NSString *result = [NSString stringWithUTF8String:value];
    mpv_free(value);
    return result ?: @"";
}

// The render queue writes one peak per timing interval. The control queue
// samples and resets the counters without blocking the producer.
static void trackPeak(atomic_uint *peak, CFTimeInterval seconds) {
    unsigned int value = (unsigned int)(seconds * 1000000);
    if (value > atomic_load(peak)) atomic_store(peak, value);
}

@interface VideoEngine ()
@property (atomic, strong) id lastPixel;
@end

@implementation VideoEngine {
    mpv_handle *_player;
    mpv_render_context *_renderer;
    CGLContextObj _gl;
    CGLPixelFormatObj _format;
    CVOpenGLTextureCacheRef _cache;
    CVPixelBufferPoolRef _pool;
    CMVideoFormatDescriptionRef _pixelFormat;
    NSDictionary *_allocationLimit, *_streamInfo;
    AVSampleBufferVideoRenderer *_display;
    AVSampleBufferVideoRenderer *_handoff;
    dispatch_queue_t _control;
    dispatch_queue_t _render;
    dispatch_source_t _ticks, _events;
    atomic_bool _diagnosticMode;
    int _tickRate;
    int _stablePaused;
    dispatch_source_t _frames;
    int _width, _height;
    NSInteger _animeLevel;
    GLuint _fbo;
    atomic_bool _closing;
    atomic_uint _rendered;
    atomic_uint _renderUS, _enqueueUS, _poolSkips;
#if SCROLL_CHECK
    atomic_uint _startGap, _lateStart, _setupTime, _mpvTime, _flushTime, _cpuTime, _idleTime;
    CFTimeInterval _lastStart, _lastEnd;
    atomic_uint_fast64_t _notified, _previousSignal;
    atomic_uint _callbackGap, _queueDelay, _signalToDisplay;
#endif
    BOOL _loaded;
    BOOL _failed;
    NSString *_path;
    double _resumeTime;
    atomic_bool _resting;
    BOOL _reopening;
    NSNumber *_pendingSeek;
    double _initialReadAhead, _fullReadAhead;
    CFTimeInterval _expandAfter;
}

- (CGSize)pictureInPictureSize { return ((VideoSurface *)_view).pictureInPictureSize; }
- (void)setPictureInPictureSize:(CGSize)size { ((VideoSurface *)_view).pictureInPictureSize = size; }

- (instancetype)init {
    if ((self = [super init])) {
        _view = [[VideoSurface alloc] initWithFrame:NSMakeRect(0, 0, 640, 360)];
        _videoLayer = ((VideoSurface *)_view).videoLayer;
        _allocationLimit = @{(id)kCVPixelBufferPoolAllocationThresholdKey: @8};
        _display = _videoLayer.sampleBufferRenderer;
        _control = dispatch_queue_create("native.mpv.control", DISPATCH_QUEUE_SERIAL);
        dispatch_queue_attr_t renderAttr = dispatch_queue_attr_make_with_qos_class(
            DISPATCH_QUEUE_SERIAL_WITH_AUTORELEASE_POOL, QOS_CLASS_USER_INTERACTIVE, 0);
        _render = dispatch_queue_create("native.mpv.render", renderAttr);
    }
    return self;
}

- (void)send:(NSDictionary *)values {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!atomic_load(&self->_closing) && self.onUpdate) self.onUpdate(values);
    });
}

- (void)fail:(NSString *)text {
    [self send:@{@"error": text}];
}

#if SCROLL_CHECK
static void requestFrame(void *context) {
    VideoEngine *engine = (__bridge VideoEngine *)context;
    uint_fast64_t empty = 0;
    uint_fast64_t now = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW);
    uint_fast64_t previous = atomic_exchange(&engine->_previousSignal, now);
    if (previous && now > previous) trackPeak(&engine->_callbackGap, (now - previous) / 1e9);
    atomic_compare_exchange_strong(&engine->_notified, &empty, now);
    dispatch_source_merge_data(engine->_frames, 1);
}
#else
static void requestFrame(void *context) {
    dispatch_source_merge_data((__bridge dispatch_source_t)context, 1);
}
#endif

- (BOOL)setupRenderer {
    CGLPixelFormatAttribute attrs[] = {kCGLPFAOpenGLProfile,
        (CGLPixelFormatAttribute)kCGLOGLPVersion_3_2_Core, kCGLPFAAccelerated, 0};
    GLint count = 0;
    if (CGLChoosePixelFormat(attrs, &_format, &count) ||
        CGLCreateContext(_format, NULL, &_gl) || CGLSetCurrentContext(_gl)) return NO;
    if (CVOpenGLTextureCacheCreate(NULL, NULL, _gl, _format, NULL, &_cache)) return NO;
    glGenFramebuffers(1, &_fbo);
    mpv_opengl_init_params gl = {.get_proc_address = getProc};
    mpv_render_param params[] = {
        {MPV_RENDER_PARAM_API_TYPE, (void *)MPV_RENDER_API_TYPE_OPENGL},
        {MPV_RENDER_PARAM_OPENGL_INIT_PARAMS, &gl}, {0}
    };
    int result = mpv_render_context_create(&_renderer, _player, params);
    CGLSetCurrentContext(NULL);
    if (result < 0) return NO;
    _frames = dispatch_source_create(DISPATCH_SOURCE_TYPE_DATA_ADD, 0, 0, _render);
    __weak VideoEngine *weak = self;
    dispatch_source_set_event_handler(_frames, ^{ [weak drawFrame]; });
    dispatch_resume(_frames);
#if SCROLL_CHECK
    mpv_render_context_set_update_callback(_renderer, requestFrame, (__bridge void *)self);
#else
    mpv_render_context_set_update_callback(_renderer, requestFrame, (__bridge void *)_frames);
#endif
    return YES;
}

- (void)resizeWidth:(int)width height:(int)height {
    if (width < 1 || height < 1 || width > 16384 || height > 16384) return;
    dispatch_async(_render, ^{
        if (atomic_load(&self->_closing) || (self->_width == width && self->_height == height)) return;
        NSDictionary *attrs = @{
            (id)kCVPixelBufferPixelFormatTypeKey: @(kCVPixelFormatType_32BGRA),
            (id)kCVPixelBufferWidthKey: @(width), (id)kCVPixelBufferHeightKey: @(height),
            (id)kCVPixelBufferIOSurfacePropertiesKey: @{},
            (id)kCVPixelBufferMetalCompatibilityKey: @YES
        };
        if (self->_pool) CVPixelBufferPoolRelease(self->_pool);
        self->_pool = NULL;
        if (CVPixelBufferPoolCreate(NULL, NULL, (__bridge CFDictionaryRef)attrs, &self->_pool)) {
            [self fail:@"无法创建视频像素缓冲池"];
            return;
        }
        self->_width = width;
        self->_height = height;
        [self drawFrameForced:YES];
    });
}

// AVKit temporarily paints its placeholder on the inline layer before
// the floating panel has a frame. Share the decoded buffer during handoff.
- (void)mirrorVideoToLayer:(AVSampleBufferDisplayLayer *)layer {
    AVSampleBufferVideoRenderer *renderer = layer.sampleBufferRenderer;
    dispatch_async(_render, ^{
        if (atomic_load(&self->_closing)) return;
        self->_handoff = renderer;
        id current = self.lastPixel;
        if (renderer && current) [self present:(__bridge CVPixelBufferRef)current toPlayer:NO];
    });
}

- (void)present:(CVPixelBufferRef)pixel toPlayer:(BOOL)update {
    // The buffer pool is stable for a video configuration. Reuse its description
    // on the render queue, including the attachment check for a format change.
    CMSampleBufferRef sample = NULL;
    CMSampleTimingInfo timing = {kCMTimeInvalid, CMClockGetTime(CMClockGetHostTimeClock()), kCMTimeInvalid};
    if (_pixelFormat && !CMVideoFormatDescriptionMatchesImageBuffer(_pixelFormat, pixel)) {
        CFRelease(_pixelFormat);
        _pixelFormat = NULL;
    }
    if (_pixelFormat || CMVideoFormatDescriptionCreateForImageBuffer(NULL, pixel, &_pixelFormat) == noErr)
        CMSampleBufferCreateReadyWithImageBuffer(NULL, pixel, _pixelFormat, &timing, &sample);
    if (!sample) {
        [self fail:@"视频帧格式转换失败"];
        return;
    }
    CFArrayRef attachments = CMSampleBufferGetSampleAttachmentsArray(sample, true);
    CFMutableDictionaryRef item = (CFMutableDictionaryRef)CFArrayGetValueAtIndex(attachments, 0);
    CFDictionarySetValue(item, kCMSampleAttachmentKey_DisplayImmediately, kCFBooleanTrue);
    if (update) {
        if (_display.requiresFlushToResumeDecoding) [_display flush];
        [_display enqueueSampleBuffer:sample];
        self.lastPixel = (__bridge id)pixel;
        atomic_fetch_add(&_rendered, 1);
    }
    if (_handoff) [_handoff enqueueSampleBuffer:sample];
    CFRelease(sample);
}

- (void)drawFrame {
#if SCROLL_CHECK
    uint_fast64_t notified = atomic_exchange(&_notified, 0);
    if (notified) {
        double lag = (clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) - notified) / 1e6;
        trackPeak(&_queueDelay, lag / 1000);
    }
#endif
    [self drawFrameForced:NO];
#if SCROLL_CHECK
    if (notified) trackPeak(&_signalToDisplay, (clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) - notified) / 1e9);
#endif
}

- (void)drawFrameForced:(BOOL)force {
    if (atomic_load(&_closing) || !_renderer || !_pool) return;
    CGLSetCurrentContext(_gl);
    uint64_t update = mpv_render_context_update(_renderer);
    if (force || (update & MPV_RENDER_UPDATE_FRAME)) {
        CFTimeInterval start = CACurrentMediaTime();
#if SCROLL_CHECK
        uint64_t cpu = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID);
        if (_lastStart) trackPeak(&_startGap, start - _lastStart);
        if (_lastEnd) trackPeak(&_idleTime, start - _lastEnd);
        _lastStart = start;
        mpv_render_frame_info info = {0};
        mpv_render_param query = {MPV_RENDER_PARAM_NEXT_FRAME_INFO, &info};
        if (mpv_render_context_get_info(_renderer, query) == 0 && info.target_time > 0) {
            int64_t late = mpv_get_time_us(_player) - info.target_time;
            if (late > 0) trackPeak(&_lateStart, late / 1e6);
        }
#endif
        CVPixelBufferRef pixel = NULL;
        CVOpenGLTextureRef texture = NULL;
        NSDictionary *limits = _allocationLimit;
        CVReturn result = CVPixelBufferPoolCreatePixelBufferWithAuxAttributes(
            NULL, _pool, (__bridge CFDictionaryRef)limits, &pixel);
        if (result == kCVReturnWouldExceedAllocationThreshold) {
            CVOpenGLTextureCacheFlush(_cache, 0);
            result = CVPixelBufferPoolCreatePixelBufferWithAuxAttributes(
                NULL, _pool, (__bridge CFDictionaryRef)limits, &pixel);
        }
        if (result == kCVReturnSuccess)
            result = CVOpenGLTextureCacheCreateTextureFromImage(NULL, _cache, pixel, NULL, &texture);
        BOOL ready = result == kCVReturnSuccess;
        if (ready) {
            glBindFramebuffer(GL_FRAMEBUFFER, _fbo);
            glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0,
                CVOpenGLTextureGetTarget(texture), CVOpenGLTextureGetName(texture), 0);
            ready = glCheckFramebufferStatus(GL_FRAMEBUFFER) == GL_FRAMEBUFFER_COMPLETE;
        }
        int skip = !ready;
        mpv_opengl_fbo fbo = {(int)_fbo, _width, _height, 0};
        mpv_render_param params[] = {{MPV_RENDER_PARAM_OPENGL_FBO, &fbo},
            {MPV_RENDER_PARAM_SKIP_RENDERING, &skip}, {0}};
#if SCROLL_CHECK
        CFTimeInterval prepared = CACurrentMediaTime();
        trackPeak(&_setupTime, prepared - start);
#endif
        int rendered = mpv_render_context_render(_renderer, params);
#if SCROLL_CHECK
        CFTimeInterval submitted = CACurrentMediaTime();
        trackPeak(&_mpvTime, submitted - prepared);
#endif
        if (ready && rendered >= 0) {
            glFlush();
            CFTimeInterval readyTime = CACurrentMediaTime();
#if SCROLL_CHECK
            trackPeak(&_flushTime, readyTime - submitted);
#endif
            trackPeak(&_renderUS, readyTime - start);
            if (!atomic_load(&_resting)) [self present:pixel toPlayer:YES];
            trackPeak(&_enqueueUS, CACurrentMediaTime() - readyTime);
        } else if (result == kCVReturnWouldExceedAllocationThreshold) {
            atomic_fetch_add(&_poolSkips, 1);
        } else {
            [self fail:@"视频纹理渲染失败"];
        }
        glBindFramebuffer(GL_FRAMEBUFFER, 0);
        if (texture) CFRelease(texture);
        if (pixel) CVPixelBufferRelease(pixel);
#if SCROLL_CHECK
        _lastEnd = CACurrentMediaTime();
        trackPeak(&_cpuTime, (clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - cpu) / 1e9);
#endif
    }
    CGLSetCurrentContext(NULL);
}

- (void)resizeOutput {
    int width = (int)number(_player, "dwidth"), height = (int)number(_player, "dheight");
    int scale = _animeLevel > 0 && MAX(width,height) <= 1920 && MIN(width,height) <= 1080 ? 2 : 1;
    [self resizeWidth:width*scale height:height*scale];
}

- (void)applyAnimeShader:(NSInteger)level {
    dispatch_async(_control, ^{
        if (!self->_player || atomic_load(&self->_closing)) return;
        NSArray *files = level == 1 ?
            @[@"Clamp_Highlights", @"Restore_CNN_M", @"Restore_CNN_S", @"Upscale_CNN_x2_M", @"AutoDownscalePre_x2", @"AutoDownscalePre_x4", @"Upscale_CNN_x2_S"] :
            @[@"Clamp_Highlights", @"Restore_CNN_VL", @"Upscale_CNN_x2_VL", @"AutoDownscalePre_x2", @"AutoDownscalePre_x4", @"Upscale_CNN_x2_M"];
        NSMutableArray *paths = [NSMutableArray array];
        if (level) {
            for (NSString *stem in files) {
                NSString *path = [NSBundle.mainBundle pathForResource:[@"Anime4K_" stringByAppendingString:stem] ofType:@"glsl" inDirectory:@"Anime4K"];
                if (!path) { [self send:@{@"shaderError":@"缺少 Anime4K 资源"}]; return; }
                [paths addObject:path];
            }
        }
        NSString *list = [paths componentsJoinedByString:@":"];
        const char *args[] = {"change-list","glsl-shaders",level ? "set" : "clr",list.UTF8String,NULL};
        if (mpv_command(self->_player,args) < 0) { [self send:@{@"shaderError":@"无法切换超分着色器"}]; return; }
        self->_animeLevel = level;
        [self resizeOutput];
    });
}

// mpv can notify from a decoder or audio thread. Drain the events on _control.
static void wakeControl(void *context) {
    dispatch_source_merge_data((__bridge dispatch_source_t)context, 1);
}

- (void)scheduleTicks:(int)hz {
    if (!_ticks || _tickRate == hz || atomic_load(&_closing)) return;
    _tickRate = hz;
    if (hz > 0) {
        dispatch_source_set_timer(_ticks, dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / hz),
                                  NSEC_PER_SEC / hz, 5 * NSEC_PER_MSEC);
    } else {
        dispatch_source_set_timer(_ticks, DISPATCH_TIME_FOREVER, DISPATCH_TIME_FOREVER, 0);
    }
}

- (BOOL)diagnostics {
    return atomic_load(&_diagnosticMode);
}
- (void)setDiagnostics:(BOOL)enabled {
    if (atomic_exchange(&_diagnosticMode, enabled) == enabled) return;
    dispatch_async(_control, ^{
        if (self->_player && !atomic_load(&self->_closing)) [self tick];
    });
}

// Once presentation has settled, free unused full-resolution surfaces.
// lastPixel and the display renderer retain the actual pause frame.
- (void)trimPausedSurfaces {
    dispatch_async(_render, ^{
        if (atomic_load(&self->_closing) || !self->_pool) return;
        CGLSetCurrentContext(self->_gl);
        glBindFramebuffer(GL_FRAMEBUFFER, self->_fbo);
        glFramebufferTexture(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, 0, 0);
        glBindFramebuffer(GL_FRAMEBUFFER, 0);
        CVOpenGLTextureCacheFlush(self->_cache, 0);
        CVPixelBufferPoolFlush(self->_pool, kCVPixelBufferPoolFlushExcessBuffers);
        CGLSetCurrentContext(NULL);
    });
}

- (void)tick {
    if (!_player || atomic_load(&_closing) || _failed) return;
    BOOL sought = NO;
    mpv_event *event;
    while ((event = mpv_wait_event(_player, 0))->event_id != MPV_EVENT_NONE) {
        if (event->event_id == MPV_EVENT_SEEK) sought = YES;
        if (event->event_id == MPV_EVENT_FILE_LOADED) {
            _loaded = YES;
            atomic_store(&_resting, false);
        }
        if (event->event_id == MPV_EVENT_PLAYBACK_RESTART && _reopening) {
            if (_pendingSeek) {
                // A seek issued while opening has no timeline yet. Only the
                // most recent target matters when the user is scrubbing.
                const char *command[] = {"seek", _pendingSeek.stringValue.UTF8String, "absolute+exact", NULL};
                _pendingSeek = nil;
                if (mpv_command(_player, command) < 0) {
                    [self fail:@"恢复播放时无法跳转到指定位置"];
                    return;
                }
            } else {
                _reopening = NO;
            }
        }
        if (event->event_id == MPV_EVENT_VIDEO_RECONFIG || event->event_id == MPV_EVENT_AUDIO_RECONFIG ||
            event->event_id == MPV_EVENT_FILE_LOADED || event->event_id == MPV_EVENT_PLAYBACK_RESTART) {
            _streamInfo = nil;
            _stablePaused = 0;
        }
        if (event->event_id == MPV_EVENT_VIDEO_RECONFIG || event->event_id == MPV_EVENT_FILE_LOADED) {
            [self resizeOutput];
        }
        if (event->event_id == MPV_EVENT_END_FILE) {
            mpv_event_end_file *end = event->data;
            if (end->reason == MPV_END_FILE_REASON_STOP && atomic_load(&_resting) && !_reopening) {
                [self disposeRenderer];
            }
            if (end->reason == MPV_END_FILE_REASON_ERROR) {
                _failed = YES;
                [self fail:[NSString stringWithFormat:@"载入视频失败 · %s", mpv_error_string(end->error)]];
                return;
            }
        }
    }
    if (!_loaded || _reopening) return;
    BOOL detailed = atomic_load(&_diagnosticMode);
    BOOL paused = flag(_player, "pause"), ended = flag(_player, "eof-reached");
    BOOL buffering = flag(_player, "paused-for-cache");
    if (_fullReadAhead > 0 && !paused && !ended && !buffering && CACurrentMediaTime() >= _expandAfter)
        [self restoreReadAhead];
    if (!_streamInfo || detailed) {
        _streamInfo = @{@"width": @(number(_player, "width")), @"height": @(number(_player, "height")),
                        @"codec": stringValue(_player, "video-format"), @"audio": stringValue(_player, "audio-codec-name")};
    }
    unsigned frames = atomic_load(&_rendered);
    BOOL ready = frames > 0 || ([_streamInfo[@"width"] intValue] == 0 && [_streamInfo[@"audio"] length] > 0);
    if (!ready) _streamInfo = nil;
    if (ready && (paused || ended) && !buffering && !sought) {
        if (_stablePaused < 3 && ++_stablePaused == 3) [self trimPausedSurfaces];
    } else {
        _stablePaused = 0;
    }
    [self scheduleTicks:_stablePaused >= 3 ? (detailed ? 2 : 0) : 8];
    double mediaTime = number(_player, "time-pos");
    CFTimeInterval sampledAt = CACurrentMediaTime();
    NSMutableDictionary *state = [@{
        @"time": @(mediaTime), @"seek": @(sought), @"host": @(sampledAt),
        @"duration": @(number(_player, "duration")), @"rate": @(number(_player, "speed")),
        @"paused": @(paused), @"buffering": @(buffering), @"ended": @(ended), @"frames": @(frames)
    } mutableCopy];
    if (_streamInfo) [state addEntriesFromDictionary:_streamInfo];
#if SCROLL_CHECK
    if (detailed) {
        state[@"mpvUS"] = @(mpv_get_time_us(_player));
        struct rusage_info_v6 info = {};
        if (proc_pid_rusage(getpid(), RUSAGE_INFO_V6, (rusage_info_t *)&info) == 0) {
            state[@"energyNJ"] = @(info.ri_energy_nj);
            state[@"footprint"] = @(info.ri_phys_footprint);
        }
    }
#endif
    if (detailed) [state addEntriesFromDictionary:@{
        @"fps": @(number(_player, "container-fps")), @"sync": @(number(_player, "avsync")),
        @"drops": @(number(_player, "frame-drop-count")),
        @"decoderDrops": @(number(_player, "decoder-frame-drop-count")),
        @"cached": @(number(_player, "demuxer-cache-duration")), @"readBPS": @(number(_player, "cache-speed")),
        @"shader": @(_animeLevel),
        @"poolSkips": @(atomic_load(&_poolSkips)),
#if SCROLL_CHECK
        @"callbackGapMS": @(atomic_exchange(&_callbackGap, 0) / 1000.0),
        @"queueMS": @(atomic_exchange(&_queueDelay, 0) / 1000.0),
        @"callbackEndMS": @(atomic_exchange(&_signalToDisplay, 0) / 1000.0),
        @"audioPTS": @(number(_player, "audio-pts")),
        @"gapMS": @(atomic_exchange(&_startGap, 0) / 1000.0),
        @"startLateMS": @(atomic_exchange(&_lateStart, 0) / 1000.0),
        @"deliveryMS": @(atomic_exchange(&_idleTime, 0) / 1000.0),
        @"cpuMS": @(atomic_exchange(&_cpuTime, 0) / 1000.0),
        @"setupMS": @(atomic_exchange(&_setupTime, 0) / 1000.0),
        @"mpvMS": @(atomic_exchange(&_mpvTime, 0) / 1000.0),
        @"flushMS": @(atomic_exchange(&_flushTime, 0) / 1000.0),
#endif
        @"renderMS": @(atomic_exchange(&_renderUS, 0) / 1000.0),
        @"enqueueMS": @(atomic_exchange(&_enqueueUS, 0) / 1000.0),
        @"hw": stringValue(_player, "hwdec-current")
    }];
    [self send:state];
}

- (void)openVideo:(NSString *)video audio:(NSString *)audio start:(double)start
             rate:(double)rate volume:(double)volume paused:(BOOL)paused {
    dispatch_async(_control, ^{
        if (atomic_load(&self->_closing)) return;
        self->_path = [video copy];
        mpv_handle *p = self->_player = mpv_create();
        if (!p) { [self fail:@"无法创建 mpv 实例"]; return; }
        NSUserDefaults *prefs = NSUserDefaults.standardUserDefaults;
        NSInteger memory = [prefs integerForKey:self.live ? @"liveCacheLimit" : @"cacheLimit"] ?: 128;
        NSInteger wait = [prefs integerForKey:self.live ? @"liveCacheDuration" : @"cacheDuration"] ?: (self.live ? 1 : 5);
        BOOL local = video.isAbsolutePath && (!audio.length || audio.isAbsolutePath);
        NSDictionary *options = @{
            @"vo": @"libmpv", @"hwdec": @"videotoolbox", @"config": @"no",
            @"input-default-bindings": @"no",
            @"keep-open": @"yes", @"network-timeout": @"16",
            // Seekable local clips already use the system file cache.
            @"cache": local ? @"no" : @"yes",
            @"demuxer-max-bytes": [@(memory).stringValue stringByAppendingString:@"MiB"],
            @"cache-pause-wait": @(wait).stringValue, @"audio-pitch-correction": @"yes",
            @"referrer": self.live
                ? @"https://live.bilibili.com/" : @"https://www.bilibili.com/",
            @"user-agent": @"Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 Version/18.0 Safari/605.1.15",
            @"speed": @(rate).stringValue, @"volume": @(volume).stringValue,
            @"start": @(start).stringValue, @"pause": paused ? @"yes" : @"no"
        };
        // Bound decoder lookahead independently of the user's network cache.
        // Live playback keeps its existing low-latency pipeline.
        BOOL decodeAhead = ![prefs objectForKey:@"decodeAhead"] || [prefs boolForKey:@"decodeAhead"];
        if (!self.live && decodeAhead) {
            if (mpv_set_option_string(p, "ad-queue-enable", "yes") < 0 ||
                mpv_set_option_string(p, "vd-queue-enable", "yes") < 0 ||
                mpv_set_option_string(p, "vd-queue-max-samples", "6") < 0) {
                [self fail:@"独立解码队列不可用，请在“线路与缓冲”中关闭后重试"];
                return;
            }
        }
#if SCROLL_CHECK
        NSString *stats = NSProcessInfo.processInfo.environment[@"PILI_MPV_STATS"];
        if (stats.length && mpv_set_option_string(p, "dump-stats", stats.fileSystemRepresentation) < 0) {
            [self fail:@"无法启用逐帧统计"];
            return;
        }
#endif
        for (NSString *key in options) {
            if (start <= 0 && [key isEqualToString:@"start"]) continue;
            if (mpv_set_option_string(p, key.UTF8String, [options[key] UTF8String]) < 0) {
                [self fail:[@"播放器选项不兼容 · " stringByAppendingString:key]];
                return;
            }
        }
        if (audio.length) {
            mpv_node value = {.format = MPV_FORMAT_STRING, .u.string = (char *)audio.UTF8String};
            mpv_node_list list = {.num = 1, .values = &value};
            mpv_node node = {.format = MPV_FORMAT_NODE_ARRAY, .u.list = &list};
            if (mpv_set_option(p, "audio-files", MPV_FORMAT_NODE, &node) < 0) {
                [self fail:@"音轨配置失败"]; return;
            }
        }
        if (mpv_initialize(p) < 0 || ![self setupRenderer]) {
            [self fail:@"播放器或硬件渲染器初始化失败"]; return;
        }
        // Do not fill the entire demuxer cache for every short visit. Always
        // allow the configured startup wait and leave fast playback untouched.
        if (!local && !self.live &&
            (![prefs objectForKey:@"releasePausedVideo"] || [prefs boolForKey:@"releasePausedVideo"])) {
            self->_initialReadAhead = MAX(6, wait + 1);
            if (rate <= 1 && !paused) [self limitInitialReadAhead];
        }
        const char *command[] = {"loadfile", video.UTF8String, "replace", NULL};
        if (mpv_command_async(p, 0, command) < 0) {
            [self fail:@"无法打开该视频"]; return;
        }
        self->_ticks = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, self->_control);
        [self scheduleTicks:8];
        __weak VideoEngine *weak = self;
        dispatch_source_set_event_handler(self->_ticks, ^{ [weak tick]; });
        dispatch_resume(self->_ticks);
        self->_events = dispatch_source_create(DISPATCH_SOURCE_TYPE_DATA_ADD, 0, 0, self->_control);
        dispatch_source_set_event_handler(self->_events, ^{
            VideoEngine *engine = weak;
            if (engine && engine->_tickRate < 8) [engine tick];
        });
        dispatch_resume(self->_events);
        mpv_set_wakeup_callback(p, wakeControl, (__bridge void *)self->_events);
    });
}

- (void)limitInitialReadAhead {
    // The previous stream may have been paused before its cache expanded.
    // Give the next visit its own grace period, keeping the original limit.
    if (_fullReadAhead == 0) {
        double original = number(_player, "cache-secs");
        if (original <= _initialReadAhead) return;
        if (mpv_set_property(_player, "cache-secs", MPV_FORMAT_DOUBLE, &_initialReadAhead) < 0) {
            [self send:@{@"shaderError": @"无法缩短预读，已保留原缓冲时长"}];
            return;
        }
        _fullReadAhead = original;
    }
    _expandAfter = CACurrentMediaTime() + 4;
}

- (void)restoreReadAhead {
    if (mpv_set_property(_player, "cache-secs", MPV_FORMAT_DOUBLE, &_fullReadAhead) < 0)
        [self send:@{@"shaderError": @"无法恢复播放缓存时长"}];
    _fullReadAhead = 0;
}

- (void)setNumber:(double)value forOption:(NSString *)option {
    dispatch_async(_control, ^{
        double v = value;
        if (!self->_player || atomic_load(&self->_closing)) return;
        if (self->_fullReadAhead > 0 && value > 1 && [option isEqualToString:@"speed"])
            [self restoreReadAhead];
        mpv_set_property_async(self->_player, 0, option.UTF8String, MPV_FORMAT_DOUBLE, &v);
    });
}

- (void)setLoopStart:(double)start end:(double)end {
    dispatch_async(_control, ^{
        if (!self->_player) return;
        BOOL enabled = start >= 0 && end > start;
        const char *a = enabled ? @(start).stringValue.UTF8String : "no";
        const char *b = enabled ? @(end).stringValue.UTF8String : "no";
        if (mpv_set_property_string(self->_player, "ab-loop-a", a) < 0 ||
            mpv_set_property_string(self->_player, "ab-loop-b", b) < 0) {
            [self send:@{@"shaderError":@"未能设置 A–B 循环"}];
        }
    });
}

- (BOOL)isResting { return atomic_load(&_resting); }

// Release idle decoding, demux and GL resources. Keep the display layer,
// its last frame and the mpv instance with its audio and loop options.
- (void)releasePausedMedia {
    dispatch_async(_control, ^{
        mpv_handle *p = self->_player;
        if (!p || atomic_load(&self->_closing) || self.live || self->_failed || !self->_loaded ||
            self->_reopening || self->_stablePaused < 3 || !flag(p, "pause") || flag(p, "eof-reached") ||
            !flag(p, "seekable") || !self.lastPixel) return;
        self->_resumeTime = number(p, "time-pos");
        atomic_store(&self->_resting, true);
        const char *command[] = {"stop", NULL};
        int result = mpv_command(p, command);
        if (result < 0) {
            atomic_store(&self->_resting, false);
            NSLog(@"暂停窗口释放失败: %s", mpv_error_string(result));
            return;
        }
        self->_loaded = NO;
        self->_streamInfo = nil;
        self->_stablePaused = 0;
        [self scheduleTicks:0];
    });
}

// Runs on _control. Reopen at the requested position, without letting the
// transient empty player publish a zero timestamp or advance the play queue.
- (void)reopenAt:(double)time paused:(BOOL)paused {
    _reopening = YES;
    [self send:@{@"reopening": @YES, @"paused": @(paused)}];
    int value = paused;
    if (_initialReadAhead > 0 && number(_player, "speed") <= 1) [self limitInitialReadAhead];
    const char *command[] = {"loadfile", _path.UTF8String, "replace", NULL};
    if ((!_renderer && ![self setupRenderer]) ||
        mpv_set_property_string(_player, "start", @(time).stringValue.UTF8String) < 0 ||
        mpv_set_property(_player, "pause", MPV_FORMAT_FLAG, &value) < 0 ||
        mpv_command(_player, command) < 0) {
        [self fail:@"无法恢复播放，请重新加载视频"];
        return;
    }
    [self scheduleTicks:8];
}

- (void)setPaused:(BOOL)paused {
    dispatch_async(_control, ^{
        if (!self->_player || atomic_load(&self->_closing)) return;
        if (atomic_load(&self->_resting) && !self->_reopening) {
            if (!paused) [self reopenAt:self->_resumeTime paused:NO];
            return;
        }
        int v = paused;
        mpv_set_property_async(self->_player, 0, "pause", MPV_FORMAT_FLAG, &v);
    });
}

- (void)seekTo:(double)position {
    dispatch_async(_control, ^{
        if (!self->_player || atomic_load(&self->_closing)) return;
        if (atomic_load(&self->_resting) && !self->_reopening) {
            [self reopenAt:position paused:YES];
            return;
        }
        if (self->_reopening) {
            self->_pendingSeek = @(position);
            return;
        }
        const char *command[] = {"seek", @(position).stringValue.UTF8String, "absolute+exact", NULL};
        mpv_command_async(self->_player, 0, command);
    });
}

- (CIImage *)currentImage {
    id pixel = self.lastPixel;
    if (!pixel) return nil;
    return [CIImage imageWithCVPixelBuffer:(__bridge CVPixelBufferRef)pixel];
}

- (void)enableVideo:(BOOL)enabled {
    dispatch_async(_control, ^{
        if (!self->_player) return;
        const char *command[] = {"set", "vid", enabled ? "auto" : "no", NULL};
        mpv_command_async(self->_player, 0, command);
    });
}

// Called from _control. The render queue must have finished its last
// draw before any GL names, pixel storage or callback sources are freed.
- (void)disposeRenderer {
    dispatch_sync(_render, ^{
        if (self->_gl) CGLSetCurrentContext(self->_gl);
        if (self->_renderer) {
            mpv_render_context_set_update_callback(self->_renderer, NULL, NULL);
            mpv_render_context_free(self->_renderer);
            self->_renderer = NULL;
        }
        if (self->_frames) dispatch_source_cancel(self->_frames);
        self->_frames = nil;
        if (self->_fbo) glDeleteFramebuffers(1, &self->_fbo);
        self->_fbo = 0;
        if (self->_cache) CFRelease(self->_cache);
        self->_cache = NULL;
        if (self->_pool) CVPixelBufferPoolRelease(self->_pool);
        self->_pool = NULL;
        if (self->_pixelFormat) CFRelease(self->_pixelFormat);
        self->_pixelFormat = NULL;
        CGLSetCurrentContext(NULL);
        if (self->_gl) CGLReleaseContext(self->_gl);
        self->_gl = NULL;
        if (self->_format) CGLReleasePixelFormat(self->_format);
        self->_format = NULL;
        self->_width = self->_height = 0;
    });
}

- (void)close {
    if (atomic_exchange(&_closing, true)) return;
    self.onUpdate = nil;
    dispatch_async(_control, ^{
        if (self->_player) mpv_set_wakeup_callback(self->_player, NULL, NULL);
        if (self->_events) dispatch_source_cancel(self->_events);
        if (self->_ticks) dispatch_source_cancel(self->_ticks);
        [self disposeRenderer];
        [self->_display flushWithRemovalOfDisplayedImage:YES completionHandler:nil];
        self->_handoff = nil;
        self.lastPixel = nil;
        if (self->_player) mpv_terminate_destroy(self->_player);
        self->_player = NULL;
        dispatch_async(dispatch_get_main_queue(), ^{ (void)self.view; });
    });
}
@end
