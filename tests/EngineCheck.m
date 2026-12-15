#import "VideoEngine.h"
#import <QuartzCore/QuartzCore.h>
#import <libproc.h>
#import <time.h>

static void waitFor(double seconds) {
    [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:seconds]];
}
static void require(BOOL value, NSString *reason) {
    if (!value) { fprintf(stderr, "FAIL %s\n", reason.UTF8String); exit(1); }
}
static struct rusage_info_v6 usage(void) {
    struct rusage_info_v6 stats = {};
    require(!proc_pid_rusage(getpid(), RUSAGE_INFO_V6, (rusage_info_t *)&stats), @"cannot read own process counters");
    return stats;
}
static int throughput(NSString *file, int speed) {
    VideoEngine *engine = [VideoEngine new];
    engine.diagnostics = YES;
    NSWindow *window = [[NSWindow alloc] initWithContentRect:NSMakeRect(150,150,640,360)
                       styleMask:NSWindowStyleMaskTitled backing:NSBackingStoreBuffered defer:NO];
    window.title = @"4K60 倍速播放检查";
    window.level = NSFloatingWindowLevel;
    NSRect area = NSScreen.mainScreen.visibleFrame;
    [window setFrameOrigin:NSMakePoint(NSMaxX(area)-window.frame.size.width-10, NSMinY(area)+12)];
    window.contentView = engine.view;
    [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
    [window makeKeyAndOrderFront:nil];
    [window orderFrontRegardless];
    __block NSDictionary *state;
    __block double maxGap = 0, maxRender = 0, maxSync = 0, maxStep = 0;
    __block BOOL measuring = NO;
    engine.onUpdate = ^(NSDictionary *row) {
        if (row[@"error"]) require(NO,row[@"error"]);
        if (!row[@"host"]) return;
        if (measuring) {
            double step = [row[@"host"] doubleValue] - [state[@"host"] doubleValue];
            double gap = [row[@"callbackGapMS"] doubleValue];
            maxGap = MAX(maxGap, gap);
            maxRender = MAX(maxRender, [row[@"renderMS"] doubleValue]);
            maxStep = MAX(maxStep,step);
            maxSync = MAX(maxSync, fabs([row[@"sync"] doubleValue]));
            int drop = [row[@"drops"] intValue] - [state[@"drops"] intValue];
            if (drop || gap > 20 || step > .17) {
                printf("t%.2f drops %d cb %.2f render %.2f late %.2f av %.2f step %.2f audio %.2f cache %.2f\n",
                       [row[@"time"] doubleValue], drop, gap, [row[@"renderMS"] doubleValue], [row[@"startLateMS"] doubleValue],
                       1000 * [row[@"sync"] doubleValue], step*1000, [row[@"audioPTS"] doubleValue], [row[@"cached"] doubleValue]);
            }
            require(![row[@"paused"] boolValue] && ![row[@"buffering"] boolValue],@"playback stopped");
        }
        state = row;
    };
    [engine openVideo:file audio:nil start:0 rate:speed volume:0 paused:NO];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 1800 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        require((window.occlusionState & NSWindowOcclusionStateVisible) != 0, @"not visible at start");
        require([state[@"width"] intValue] == 3840 && [state[@"height"] intValue] == 2160 &&
            [state[@"fps"] doubleValue] > 59 && [state[@"rate"] doubleValue] == speed &&
            [state[@"hw"] isEqualToString:@"videotoolbox"] && [state[@"audio"] length], @"incorrect input");
        NSDictionary *first = state;
        uint64_t cpu = clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID);
        measuring = YES;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 22 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
            measuring = NO;
            double wall = [state[@"host"] doubleValue] - [first[@"host"] doubleValue];
            double time = [state[@"time"] doubleValue] - [first[@"time"] doubleValue];
            int frames = [state[@"frames"] intValue] - [first[@"frames"] intValue];
            int drops = [state[@"drops"] intValue] - [first[@"drops"] intValue];
            double used = (clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID) - cpu) / 1e9;
            printf("mpv window %lld %lld\n", [first[@"mpvUS"] longLongValue], [state[@"mpvUS"] longLongValue]);
            printf("process joules %.3f, footprint %.1f MiB\n",
                ([state[@"energyNJ"] doubleValue] - [first[@"energyNJ"] doubleValue]) / 1e9,
                [state[@"footprint"] doubleValue] / 1048576.0);
            printf("4K60 %dx wall %.3f played %.3f frames %d rate %.2f drops %d callbackGapMS %.2f renderMS %.2f syncMS %.2f stepMS %.2f cpu %.2f%%\n",
                speed, wall, time, frames, frames/wall, drops, maxGap, maxRender, maxSync*1000, maxStep*1000, used*100/wall);
            require([state[@"decoderDrops"] intValue] == 0 && [state[@"poolSkips"] intValue] == 0 && fabs(time/wall-speed)<.1, @"decoder, pool or speed");
            require((window.occlusionState & NSWindowOcclusionStateVisible) != 0, @"not visible");
            [engine close];
            [window orderOut:nil];
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 250*NSEC_PER_MSEC),dispatch_get_main_queue(), ^{ exit(0); });
        });
    });
    [NSApp run];
    return 0;
}

// A moving test clip with audio is required. Clock progress alone misses a
// stalled picture, and the pool can recycle a pixel buffer between samples.
static uint64_t pictureHash(VideoEngine *engine) {
    __attribute__((objc_precise_lifetime)) CIImage *image = engine.currentImage;
    CVPixelBufferRef pixel = image.pixelBuffer;
    require(pixel && CVPixelBufferGetPixelFormatType(pixel) == kCVPixelFormatType_32BGRA &&
            CVPixelBufferLockBaseAddress(pixel, kCVPixelBufferLock_ReadOnly) == kCVReturnSuccess,
            @"no readable video frame");
    const uint8_t *base = CVPixelBufferGetBaseAddress(pixel);
    uint64_t hash = 0;
    for (size_t y = 0; y < CVPixelBufferGetHeight(pixel); y += 11) {
        const uint32_t *row = (const uint32_t *)(base + y * CVPixelBufferGetBytesPerRow(pixel));
        for (size_t x = 0; x < CVPixelBufferGetWidth(pixel); x += 13) hash = hash * 31 + row[x];
    }
    CVPixelBufferUnlockBaseAddress(pixel, kCVPixelBufferLock_ReadOnly);
    return hash;
}

static int resumeCheck(NSString *file, double hold) {
    require(isfinite(hold) && hold > 0, @"expected a positive pause duration in seconds");
    VideoEngine *engine = [VideoEngine new];
    __block NSDictionary *state;
    engine.onUpdate = ^(NSDictionary *data) {
        require(!data[@"error"], data[@"error"]);
        if (data[@"time"]) state = data;
    };
    [engine openVideo:file audio:nil start:0 rate:1 volume:0 paused:NO];
    CFTimeInterval deadline = CACurrentMediaTime() + 6;
    while ([state[@"time"] doubleValue] < 1 && CACurrentMediaTime() < deadline) waitFor(.05);
    require([state[@"audio"] length] && [state[@"frames"] intValue] > 1, @"missing audio or moving video");
    [engine setPaused:YES];
    waitFor(1);
    double position = [state[@"time"] doubleValue];
    unsigned frames = [state[@"frames"] unsignedIntValue];
    uint64_t still = pictureHash(engine);
    require([state[@"paused"] boolValue], @"pause not confirmed");
    printf("holding %s at %.2f for %.1fs\n", [state[@"codec"] UTF8String], position, hold);
    fflush(stdout);
    waitFor(hold);
    require([state[@"paused"] boolValue] && position == [state[@"time"] doubleValue] &&
            still == pictureHash(engine), @"pause did not hold");
    [engine setPaused:NO];
    deadline = CACurrentMediaTime() + 4;
    while ([state[@"time"] doubleValue] < position + 1 && CACurrentMediaTime() < deadline) waitFor(.05);
    uint64_t resumed = pictureHash(engine);
    waitFor(.6);
    require(![state[@"paused"] boolValue] && [state[@"time"] doubleValue] > position + 1.3 &&
            [state[@"frames"] unsignedIntValue] > frames + 2 && resumed != still && pictureHash(engine) != resumed,
            @"media clock or moving picture did not resume");
    printf("PASS resumed at %.2f, %u new frames, picture changed twice\n",
           [state[@"time"] doubleValue], [state[@"frames"] unsignedIntValue] - frames);
    [engine close];
    waitFor(.25);
    return 0;
}

// Exercise the same pause frame through an idle seek, a second release
// and a playing resume. This also covers DASH-style separate audio.
static int releaseCheck(NSString *file, NSString *audio) {
    VideoEngine *engine = [VideoEngine new];
    __block NSDictionary *latest;
    __block int reopened = 0;
    engine.diagnostics = YES;
    engine.onUpdate = ^(NSDictionary *update) {
        require(!update[@"error"] && !update[@"shaderError"], update[@"error"] ?: update[@"shaderError"]);
        if (update[@"reopening"]) ++reopened;
        if (update[@"time"]) latest = update;
    };
    [engine openVideo:file audio:audio start:2.25 rate:1 volume:0 paused:YES];
    waitFor(1.5);
    require([latest[@"paused"] boolValue] && [latest[@"audio"] length], @"missing paused audio");
    for (int pass = 1; pass <= 2; pass++) {
        CIImage *frame = engine.currentImage;
        require(frame.pixelBuffer != nil, @"missing pause picture");
        double position = [latest[@"time"] doubleValue];
        [engine releasePausedMedia];
        waitFor(0.7);
        require(engine.currentImage.pixelBuffer == frame.pixelBuffer, @"pause frame changed during release");
        require([latest[@"time"] doubleValue] == position, @"idle window lost its position");
        [engine setPaused:YES];
        [engine setNumber:1.5 forOption:@"speed"];
        if (pass == 1) [engine seekTo:6.25];
        else [engine setPaused:NO];
        waitFor(1.25);
        printf("pass %d reopens %d position %.2f paused %d audio %s rate %.2f\n", pass, reopened,
               [latest[@"time"] doubleValue], [latest[@"paused"] boolValue], [latest[@"audio"] UTF8String],
               [latest[@"rate"] doubleValue]);
        require(reopened == pass && engine.currentImage.pixelBuffer != frame.pixelBuffer, @"did not redraw after release");
        require([latest[@"audio"] length] && [latest[@"rate"] doubleValue] == 1.5, @"lost audio or speed");
        if (pass == 1) {
            require([latest[@"paused"] boolValue] && fabs([latest[@"time"] doubleValue] - 6.25) < .25, @"idle seek");
            [engine setLoopStart:6.2 end:7.2];
        } else {
            require(![latest[@"paused"] boolValue] && [latest[@"time"] doubleValue] > 6.2
                    && [latest[@"time"] doubleValue] < 7.3, @"resume outside loop");
        }
    }
    [engine setLoopStart:-1 end:-1];
    [engine releasePausedMedia];
    waitFor(1.1);
    require([latest[@"time"] doubleValue] > 7.3, @"running media released");
    [engine setPaused:YES];
    waitFor(0.75);
    [engine releasePausedMedia];
    waitFor(0.5);
    require(engine.isResting, @"engine still holds the paused stream");
    [engine setPaused:NO];
    [engine seekTo:3.25];
    [engine seekTo:12.5];
    [engine setPaused:YES];
    waitFor(1.4);
    require(reopened == 3 && !engine.isResting && [latest[@"paused"] boolValue]
            && fabs([latest[@"time"] doubleValue] - 12.5) < .25, @"rapid pause and seek during resume");
    [engine releasePausedMedia];
    waitFor(0.55);
    require(engine.isResting, @"could not release after rapid seek");
    [engine close];
    waitFor(0.25);
    require(!engine.currentImage, @"held pause frame after close");
    puts("PASS idle seek, resume, coalesced seeks, external audio, speed, loop, playing exclusion and closing idle engine");
    return 0;
}

// Isolate the transport buffer, pixel pool and shutdown phases from SwiftUI.
static int idleMemory(NSString *stream) {
    NSMutableArray<VideoEngine *> *engines = [NSMutableArray array];
    __block double cached = 0, firstCache = 0;
    for (int i=0; i<5; ++i) {
        VideoEngine *engine = [VideoEngine new];
        [engines addObject:engine];
        engine.diagnostics = YES;
        engine.onUpdate = ^(NSDictionary *state) {
            require(!state[@"error"], state[@"error"]);
            if (i == 4 && state[@"cached"]) cached = [state[@"cached"] doubleValue];
            if (i == 0 && state[@"cached"]) firstCache = [state[@"cached"] doubleValue];
        };
        [engine openVideo:stream audio:nil start:0 rate:1 volume:0 paused:NO];
        waitFor(1.3);
        @autoreleasepool {
            require(engine.currentImage != nil, @"no frame");
        }
        if (i < 4) [engine setPaused:YES];
    }
    void (^sample)(NSString *) = ^(NSString *label) {
        printf("%s %.1f MiB last cached %.1fs\n", label.UTF8String,
               usage().ri_phys_footprint / 1048576., cached);
        fflush(stdout);
    };
    sample(@"open");
    for (int i = 0; i < 4; ++i) [engines[i] releasePausedMedia];
    waitFor(4.0);
    sample(@"resting");
    [engines.lastObject setPaused:YES];
    [engines.firstObject setPaused:NO];
    waitFor(1.1);
    printf("resumed first cached %.1fs\n", firstCache);
    double initial = firstCache;
    waitFor(4);
    printf("continued first cached %.1fs\n", firstCache);
    require(initial > 0 && firstCache > initial && !engines.firstObject.isResting, @"resume cache did not expand");
    for (int i = 0; i < 4; ++i) [engines[i] close];
    waitFor(2.0);
    sample(@"closed 4");
    [engines.lastObject close];
    waitFor(1.0);
    sample(@"closed 5");
    return 0;
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        require(argc >= 2, @"expected a local test file");
        [NSApplication sharedApplication];
        NSString *file = [NSString stringWithUTF8String:argv[1]];
        NSString *stream = NSProcessInfo.processInfo.environment[@"PILI_MEMORY_STREAM"];
        if (stream.length && [file isEqualToString:@"--memory"]) return idleMemory(stream);
        require([NSFileManager.defaultManager isReadableFileAtPath:file], @"file unavailable");
        if (argc >= 3 && !strcmp(argv[2], "--resume"))
            return resumeCheck(file, argc >= 4 ? atof(argv[3]) : 15);
        if (argc >= 3 && !strcmp(argv[2], "--throughput")) return throughput(file, argc >= 4 && !strcmp(argv[3], "--normal") ? 1 : 3);
        if (argc >= 3 && !strcmp(argv[2], "--release"))
            return releaseCheck(file, argc > 3 ? [NSString stringWithUTF8String:argv[3]] : nil);
        NSMutableArray<VideoEngine *> *engines = [NSMutableArray array];
        NSMutableArray<NSWindow *> *windows = [NSMutableArray array];
        BOOL loopCheck = NSProcessInfo.processInfo.arguments.count > 2 && !strcmp(argv[2], "--loop");
        __block int samples = 0, details = 0, backward = 0;
        __block double position = -1;
        __block BOOL paused = NO;
        __block NSString *failure;
        for (int i=0; i<4; i++) {
            VideoEngine *engine = [VideoEngine new];
            [engines addObject:engine];
            NSWindow *window = [[NSWindow alloc] initWithContentRect:NSMakeRect(80+20*i,100+25*i,320,180)
                     styleMask:NSWindowStyleMaskTitled backing:NSBackingStoreBuffered defer:NO];
            window.title = @"暂停窗口检查";
            window.contentView = engine.view;
            [windows addObject:window];
            [window orderBack:nil];
            engine.onUpdate = ^(NSDictionary *data) {
                if (data[@"error"] || data[@"shaderError"]) failure = data[@"error"] ?: data[@"shaderError"];
                if (!data[@"time"]) return;
                ++samples;
                if (data[@"drops"]) ++details;
                if (i == 0) {
                    double next = [data[@"time"] doubleValue];
                    if (position > next + 0.4) ++backward;
                    position = next;
                    paused = [data[@"paused"] boolValue];
                    if (loopCheck) printf("tick %.3f time %.3f paused %d seeking %d frames %d wraps %d\n",
                        [data[@"host"] doubleValue], next, paused, [data[@"seek"] boolValue],
                        [data[@"frames"] intValue],backward);
                }
            };
            [engine openVideo:file audio:nil start:1 rate:1 volume:0 paused:YES];
        }
        waitFor(2.0);
        for (VideoEngine *engine in engines) require(engine.currentImage != nil, failure ?: @"no paused first frame");
        require(paused && fabs(position - 1) < 0.25, @"initial pause position");
        for (int pass=1; !loopCheck && pass<=2; ++pass) {
            samples = details = 0;
            struct rusage_info_v6 start = usage();
            uint64_t cpu = clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID);
            CFTimeInterval clock = CACurrentMediaTime();
            waitFor(5);
            struct rusage_info_v6 end = usage();
            double elapsed = CACurrentMediaTime() - clock;
            double used = (clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID)-cpu) / 1e6;
            printf("process energy %.3f mJ\n", (end.ri_energy_nj - start.ri_energy_nj) / 1e6);
            printf("4 paused pass %d wall %.3f s cpu %.2f ms cpuPct %.3f updates %d diagnostics %d interruptWakeups %llu pkgIdleWakeups %llu\n",
                  pass, elapsed, used, used/elapsed/10, samples, details, end.ri_interrupt_wkups-start.ri_interrupt_wkups,
                  end.ri_pkg_idle_wkups-start.ri_pkg_idle_wkups);
        }
        VideoEngine *first = engines.firstObject;
        [first seekTo:4];
        waitFor(0.4);
        require(paused && fabs(position - 4) < 0.28, @"paused seek did not update");
        [first setLoopStart:4 end:5];
        backward = 0;
        CFTimeInterval resume = CACurrentMediaTime();
        [first setPaused:NO];
        // Count two wraps from a moving media clock. Report renderer/audio
        // startup separately so it cannot consume part of the loop interval.
        while ((paused || position < 4.1) && CACurrentMediaTime() - resume < 2.0) waitFor(0.01);
        printf("resume to time 4.1s took %.3fs\n", CACurrentMediaTime() - resume);
        require(!paused && position >= 4.1 && position < 5, failure ?: @"clock failed to resume in A-B range");
        waitFor(2.6);
        printf("loop position %.3f backward %d\n", position, backward);
        require(!paused && backward >= 2 && position < 5.2, failure ?: @"A-B loop failed");
        [first setLoopStart:-1 end:-1];
        waitFor(1.5);
        require(position > 5, @"loop failed to end");
        [first setPaused:YES];
        waitFor(0.3);
        require(paused, @"pause did not update");
        require(!failure, failure);
        for (VideoEngine *engine in engines) [engine close];
        for (NSWindow *window in windows) [window orderOut:nil];
        waitFor(0.2);
        puts("PASS paused video startup, seek, resume, A-B repeat and reset, pause and teardown");
    }
}
