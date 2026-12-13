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

@interface VideoSurface : NSView
@end
@implementation VideoSurface
- (CALayer *)makeBackingLayer {
    AVSampleBufferDisplayLayer *layer = [AVSampleBufferDisplayLayer layer];
    layer.videoGravity = AVLayerVideoGravityResizeAspect;
    layer.backgroundColor = NSColor.blackColor.CGColor;
    return layer;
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
    AVSampleBufferVideoRenderer *_display;
    dispatch_queue_t _control;
    dispatch_queue_t _render;
    dispatch_source_t _ticks;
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
    atomic_uint_fast64_t _notified;
#endif
    BOOL _loaded;
    BOOL _failed;
}

- (instancetype)init {
    if ((self = [super init])) {
        _view = [[VideoSurface alloc] initWithFrame:NSMakeRect(0, 0, 640, 360)];
        _view.wantsLayer = YES;
        _display = ((AVSampleBufferDisplayLayer *)_view.layer).sampleBufferRenderer;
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
    atomic_compare_exchange_strong(&engine->_notified, &empty, clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW));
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

- (void)present:(CVPixelBufferRef)pixel {
    CMVideoFormatDescriptionRef fmt = NULL;
    CMSampleBufferRef sample = NULL;
    CMSampleTimingInfo timing = {kCMTimeInvalid, CMClockGetTime(CMClockGetHostTimeClock()), kCMTimeInvalid};
    if (CMVideoFormatDescriptionCreateForImageBuffer(NULL, pixel, &fmt) == noErr) {
        CMSampleBufferCreateReadyWithImageBuffer(NULL, pixel, fmt, &timing, &sample);
        CFRelease(fmt);
    }
    if (!sample) {
        [self fail:@"视频帧格式转换失败"];
        return;
    }
    CFArrayRef attachments = CMSampleBufferGetSampleAttachmentsArray(sample, true);
    CFMutableDictionaryRef item = (CFMutableDictionaryRef)CFArrayGetValueAtIndex(attachments, 0);
    CFDictionarySetValue(item, kCMSampleAttachmentKey_DisplayImmediately, kCFBooleanTrue);
    if (_display.requiresFlushToResumeDecoding) [_display flush];
    [_display enqueueSampleBuffer:sample];
    self.lastPixel = (__bridge id)pixel;
    atomic_fetch_add(&_rendered, 1);
    CFRelease(sample);
}

- (void)drawFrame {
#if SCROLL_CHECK
    uint_fast64_t notified = atomic_exchange(&_notified, 0);
    if (notified) {
        double lag = (clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) - notified) / 1e6;
        if (lag > 5.56) fprintf(stderr, "render queue delay %.2f ms at host %.3f\n", lag, CACurrentMediaTime());
    }
#endif
    [self drawFrameForced:NO];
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
        NSDictionary *limits = @{(id)kCVPixelBufferPoolAllocationThresholdKey: @8};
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
            [self present:pixel];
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

- (void)tick {
    if (!_player || atomic_load(&_closing) || _failed) return;
    BOOL sought = NO;
    mpv_event *event;
    while ((event = mpv_wait_event(_player, 0))->event_id != MPV_EVENT_NONE) {
        if (event->event_id == MPV_EVENT_SEEK) sought = YES;
        if (event->event_id == MPV_EVENT_FILE_LOADED) _loaded = YES;
        if (event->event_id == MPV_EVENT_VIDEO_RECONFIG || event->event_id == MPV_EVENT_FILE_LOADED) {
            [self resizeOutput];
        }
        if (event->event_id == MPV_EVENT_END_FILE) {
            mpv_event_end_file *end = event->data;
            if (end->reason == MPV_END_FILE_REASON_ERROR) {
                _failed = YES;
                [self fail:[NSString stringWithFormat:@"载入视频失败 · %s", mpv_error_string(end->error)]];
                return;
            }
        }
    }
    if (!_loaded) return;
    double mediaTime = number(_player, "time-pos");
    CFTimeInterval sampledAt = CACurrentMediaTime();
    [self send:@{@"time": @(mediaTime), @"seek": @(sought), @"host": @(sampledAt), @"duration": @(number(_player, "duration")),
        @"paused": @(flag(_player, "pause")), @"buffering": @(flag(_player, "paused-for-cache")),
        @"ended": @(flag(_player, "eof-reached")), @"rate": @(number(_player, "speed")),
        @"width": @(number(_player, "width")), @"height": @(number(_player, "height")),
        @"fps": @(number(_player, "container-fps")), @"sync": @(number(_player, "avsync")),
        @"drops": @(number(_player, "frame-drop-count")), @"frames": @(atomic_load(&_rendered)),
        @"decoderDrops": @(number(_player, "decoder-frame-drop-count")),
        @"cached": @(number(_player, "demuxer-cache-duration")), @"readBPS": @(number(_player, "cache-speed")),
        @"shader": @(_animeLevel),
        @"poolSkips": @(atomic_load(&_poolSkips)),
#if SCROLL_CHECK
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
        @"codec": stringValue(_player, "video-format"), @"hw": stringValue(_player, "hwdec-current"),
        @"audio": stringValue(_player, "audio-codec-name")}];
}

- (void)openVideo:(NSString *)video audio:(NSString *)audio start:(double)start
             rate:(double)rate volume:(double)volume paused:(BOOL)paused {
    dispatch_async(_control, ^{
        if (atomic_load(&self->_closing)) return;
        mpv_handle *p = self->_player = mpv_create();
        if (!p) { [self fail:@"无法创建 mpv 实例"]; return; }
        NSUserDefaults *prefs = NSUserDefaults.standardUserDefaults;
        NSNumber *memory = [prefs objectForKey:self.live ? @"liveCacheLimit" : @"cacheLimit"] ?: @128;
        NSNumber *wait = [prefs objectForKey:self.live ? @"liveCacheDuration" : @"cacheDuration"] ?: (self.live ? @1 : @5);
        NSDictionary *options = @{
            @"vo": @"libmpv", @"hwdec": @"videotoolbox", @"config": @"no",
            @"input-default-bindings": @"no",
            @"keep-open": @"yes", @"network-timeout": @"16", @"cache": @"yes",
            @"demuxer-max-bytes": [memory.stringValue stringByAppendingString:@"MiB"],
            @"cache-pause-wait": wait.stringValue, @"audio-pitch-correction": @"yes",
            @"referrer": self.live
                ? @"https://live.bilibili.com/" : @"https://www.bilibili.com/",
            @"user-agent": @"Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 Version/18.0 Safari/605.1.15",
            @"speed": @(rate).stringValue, @"volume": @(volume).stringValue,
            @"start": @(start).stringValue, @"pause": paused ? @"yes" : @"no"
        };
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
        const char *command[] = {"loadfile", video.UTF8String, "replace", NULL};
        if (mpv_command_async(p, 0, command) < 0) {
            [self fail:@"无法打开该视频"]; return;
        }
        self->_ticks = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, self->_control);
        dispatch_source_set_timer(self->_ticks, DISPATCH_TIME_NOW, NSEC_PER_SEC / 8, 5 * NSEC_PER_MSEC);
        __weak VideoEngine *weak = self;
        dispatch_source_set_event_handler(self->_ticks, ^{ [weak tick]; });
        dispatch_resume(self->_ticks);
    });
}

- (void)setNumber:(double)value forOption:(NSString *)option {
    dispatch_async(_control, ^{
        double v = value;
        if (self->_player) mpv_set_property_async(self->_player, 0, option.UTF8String, MPV_FORMAT_DOUBLE, &v);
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

- (void)setPaused:(BOOL)paused {
    dispatch_async(_control, ^{
        int v = paused;
        if (self->_player) mpv_set_property_async(self->_player, 0, "pause", MPV_FORMAT_FLAG, &v);
    });
}

- (void)seekTo:(double)position {
    dispatch_async(_control, ^{
        const char *command[] = {"seek", @(position).stringValue.UTF8String, "absolute+exact", NULL};
        if (self->_player) mpv_command_async(self->_player, 0, command);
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

- (void)close {
    if (atomic_exchange(&_closing, true)) return;
    self.onUpdate = nil;
    dispatch_async(_control, ^{
        if (self->_ticks) dispatch_source_cancel(self->_ticks);
        dispatch_sync(self->_render, ^{
            if (self->_gl) CGLSetCurrentContext(self->_gl);
            if (self->_renderer) {
                mpv_render_context_set_update_callback(self->_renderer, NULL, NULL);
                mpv_render_context_free(self->_renderer);
                self->_renderer = NULL;
            }
            if (self->_frames) dispatch_source_cancel(self->_frames);
            if (self->_fbo) glDeleteFramebuffers(1, &self->_fbo);
            if (self->_cache) CFRelease(self->_cache);
            if (self->_pool) CVPixelBufferPoolRelease(self->_pool);
            CGLSetCurrentContext(NULL);
            if (self->_gl) CGLReleaseContext(self->_gl);
            if (self->_format) CGLReleasePixelFormat(self->_format);
            [self->_display flush];
            self.lastPixel = nil;
        });
        if (self->_player) mpv_terminate_destroy(self->_player);
        self->_player = NULL;
        dispatch_async(dispatch_get_main_queue(), ^{ (void)self.view; });
    });
}
@end
