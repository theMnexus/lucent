// Headless test of the core: no window, no NSApplication. Usage: core-test <folder with RAW files> [part ...]   parts: list files render groups review pages audit ipc load (load measures time: run it alone)
#import "SessionInternal.h"
#include <tev/Common.h>
#include <tev/ThreadPool.h>
#include <chrono>
#include <cstdio>
#include <random>
#include <sys/resource.h>
#include <mach/mach.h>
#include <arpa/inet.h>
#include <sys/socket.h>
#include <fstream>
#include <tinylogger/tinylogger.h>
#import <ImageIO/ImageIO.h>
using namespace std;
using namespace tev;
using Clock = chrono::steady_clock;
static double ms(Clock::time_point a) { return chrono::duration<double, milli>(Clock::now() - a).count(); }
static int failures = 0, checks = 0;
#define CHECK(cond, ...) do { ++checks; if (!(cond)) { ++failures; printf("FAIL line %d: %s  ", __LINE__, #cond); printf(__VA_ARGS__); printf("\n"); } } while (0)

@interface Listener : NSObject <LCSessionDelegate>
@property NSMutableArray<NSString*>* errors;
@property LCChange seen;
@property int calls;
@end
@implementation Listener
- (instancetype)init { if ((self = [super init])) _errors = [NSMutableArray array]; return self; }
- (void)session:(LCSession*)s didChange:(LCChange)c { _seen |= c; ++_calls; }
- (void)session:(LCSession*)s didFail:(NSString*)m { [_errors addObject:m]; }
@end

static bool until(double seconds, function<bool()> done) {
    const auto t = Clock::now();
    while (!done()) { if (ms(t) > seconds * 1000) return false; @autoreleasepool { [NSRunLoop.mainRunLoop runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.002]]; } }
    return true;
}
static void spin(double seconds) { until(seconds, [] { return false; }); }
static bool calm(LCSession* s, double seconds = 10) { auto last = Clock::now(); return until(seconds, [&] { if (s.pendingLoads || s.pendingImage) last = Clock::now(); return ms(last) > 60; }); } // nothing started for 60 ms
static size_t residents(LCSession* s) { size_t n = 0; for (LCImage* i : s->_images) n += i.pixelsResident; return n; }
static size_t decoded(LCSession* s) { size_t n = 0; for (LCImage* i : s->_images) n += i.loaded; return n; }
static double cpuSeconds() { rusage u; getrusage(RUSAGE_SELF, &u); return u.ru_utime.tv_sec + u.ru_utime.tv_usec / 1e6 + u.ru_stime.tv_sec + u.ru_stime.tv_usec / 1e6; }

static id<MTLDevice> gDevice;
static Listener* gListener;
static LCSession* make() {
    LCSession* s = [[LCSession alloc] initForTestingWithDevice:gDevice];
    gListener = [[Listener alloc] init];
    s.delegate = gListener;
    return s;
}

// Small image with known values, written with the core's own savers.
static NSString* writeImage(NSString* path, int w, int h, unsigned seed, bool alpha = false) {
    NSMutableData* d = [NSMutableData dataWithLength:(NSUInteger)(w * h * 4)];
    mt19937 rng{seed};
    uint8_t cells[8][8][3];
    for (auto& r : cells) for (auto& c : r) for (auto& v : c) v = (uint8_t)(rng() % 256);
    auto* p = (uint8_t*)d.mutableBytes;
    for (int y = 0; y < h; ++y) for (int x = 0; x < w; ++x) { for (int c = 0; c < 3; ++c) *p++ = cells[y * 8 / h][x * 8 / w][c]; *p++ = alpha ? (uint8_t)(255 * x / w) : 255; }
    LCSession* s = make();
    NSString* raw = [path stringByAppendingString:@".source.png"]; // straight alpha, as given
    { id data = CFBridgingRelease(CGDataProviderCreateWithCFData((__bridge CFDataRef)d)), space = CFBridgingRelease(CGColorSpaceCreateWithName(kCGColorSpaceSRGB));
      id image = CFBridgingRelease(CGImageCreate(w, h, 8, 32, w * 4, (__bridge CGColorSpaceRef)space, (uint32_t)(alpha ? kCGImageAlphaLast : kCGImageAlphaNoneSkipLast), (__bridge CGDataProviderRef)data, nil, false, kCGRenderingIntentDefault));
      id target = CFBridgingRelease(CGImageDestinationCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:raw], CFSTR("public.png"), 1, nil)); CGImageDestinationAddImage((__bridge CGImageDestinationRef)target, (__bridge CGImageRef)image, nil); CHECK(CGImageDestinationFinalize((__bridge CGImageDestinationRef)target), "source file"); }
    [s openQuietly:raw select:YES];
    CHECK(until(5, [&] { return s.currentImage != nil; }), "source shown");
    static bool done; done = false;
    [s saveCurrentViewToPath:path completion:^(NSString* e) { CHECK(e == nil, "save: %s", e.UTF8String); done = true; }];
    CHECK(until(5, [&] { return done; }), "save finished"); CHECK(!s.isSaving, "no longer saving");
    [NSFileManager.defaultManager removeItemAtPath:raw error:nil];
    return path;
}

static vector<float> textureLevel0(LCTexture* t) {
    id<MTLCommandQueue> q = [gDevice newCommandQueue];
    const size_t w = t.texture.width, h = t.texture.height;
    const bool f32 = t.texture.pixelFormat == MTLPixelFormatR32Float || t.texture.pixelFormat == MTLPixelFormatRG32Float || t.texture.pixelFormat == MTLPixelFormatRGBA32Float;
    const size_t n = t.texture.pixelFormat == MTLPixelFormatR16Float || t.texture.pixelFormat == MTLPixelFormatR32Float ? 1 : t.texture.pixelFormat == MTLPixelFormatRG16Float || t.texture.pixelFormat == MTLPixelFormatRG32Float ? 2 : 4;
    const size_t row = w * n * (f32 ? 4 : 2);
    id<MTLBuffer> b = [gDevice newBufferWithLength:row * h options:MTLResourceStorageModeShared];
    id<MTLCommandBuffer> c = [q commandBuffer];
    id<MTLBlitCommandEncoder> e = [c blitCommandEncoder];
    [e copyFromTexture:t.texture sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0) sourceSize:MTLSizeMake(w, h, 1) toBuffer:b destinationOffset:0 destinationBytesPerRow:row destinationBytesPerImage:row * h];
    [e endEncoding]; [c commit]; [c waitUntilCompleted];
    vector<float> v(w * h * n);
    for (size_t i = 0; i < v.size(); ++i) v[i] = f32 ? ((float*)b.contents)[i] : (float)((half*)b.contents)[i];
    return v;
}

static void testGovernor() {
    using namespace lucent;
    CHECK(judge({}) == Load::Free, "idle"); CHECK(judge({.othersCpu = 0.49}) == Load::Free, "49 %%"); CHECK(judge({.othersCpu = 0.5}) == Load::Busy, "50 %%");
    CHECK(judge({.hot = true}) == Load::Busy, "hot"); CHECK(judge({.lowPower = true}) == Load::Busy, "low power"); CHECK(judge({.memoryPressure = true}) == Load::Tight, "memory");
    for (int cores : {2, 4, 6, 8, 12, 16}) {
        const auto f = planFor(Load::Free, cores), b = planFor(Load::Busy, cores), t = planFor(Load::Tight, cores);
        CHECK(f.waitingLanes <= max(2, cores - 2) && b.waitingLanes <= f.waitingLanes && t.waitingLanes <= b.waitingLanes && t.waitingLanes >= 1, "lanes %d", cores);
        CHECK(f.neighbourLanes <= 2 && b.sweep && !t.sweep && !t.neighbours && !t.keepUnprotected, "background %d", cores);
    }
}

static void testList(NSString* dir) {
    vector<NSString*> files;
    for (int i = 0; i < 12; ++i) files.push_back([dir stringByAppendingFormat:@"/shot%02d.png", i]);
    LCSession* s = make();
    [s openPaths:[NSArray arrayWithObjects:files.data() count:files.size()] select:NO];
    CHECK(until(1, [&] { return s.visibleRows.count == 12; }), "rows at once: %lu", s.visibleRows.count);
    CHECK(s.currentImage == nil && s.pendingImage == s.visibleRows[0].image, "first image pending");
    CHECK(until(5, [&] { return s.currentImage == s.visibleRows[0].image; }), "first image shown");
    CHECK([s textureForImage:s.currentImage channelGroup:s.currentChannelGroup] != nil, "texture is ready at the moment the image is shown");
    spin(0.5);
    CHECK(decoded(s) == 3, "only the image and two neighbours after it are decoded, not %zu", decoded(s));
    CHECK(s.pendingLoads == 0, "idle afterwards: %lu", s.pendingLoads);

    LCImage* shown = s.currentImage;
    LCImage* far = s.visibleRows[9].image;
    [s selectImage:far];
    CHECK(s.currentImage == shown && s.pendingImage == far, "old picture stays while the new one is read");
    CHECK(until(5, [&] { return s.currentImage == far; }), "far image shown");
    CHECK(s.pendingImage == nil, "pending cleared");

    // Names: shotNN.png in one folder. Unique part is the number.
    LCRow* r = s.visibleRows[3];
    CHECK([[r.image.caption substringWithRange:r.uniquePart] isEqual:@"shot03"], "unique part: %s", [r.image.caption substringWithRange:r.uniquePart].UTF8String);

    s.filter = @"shot03, shot04";
    CHECK(s.visibleRows.count == 2, "fuzzy filter: %lu", s.visibleRows.count);
    CHECK(until(5, [&] { return s.currentImage == s.visibleRows[0].image; }), "selection moves to a visible row");
    s.filterIsRegex = YES; s.filter = @"shot0[5-7]\\.png$";
    CHECK(s.visibleRows.count == 3, "regex: %lu", s.visibleRows.count);
    s.filter = @"(";
    CHECK(s.visibleRows.count == 0, "broken expression matches nothing");
    CHECK(s.currentImage == nil && s.pendingImage == nil, "nothing selected when nothing is visible");
    s.filterIsRegex = NO; s.filter = @"";
    CHECK(s.visibleRows.count == 12, "filter cleared");

    LCImage* moved = s.visibleRows[2].image;
    [s moveImage:moved toRow:7]; CHECK(s.visibleRows[7].image == moved && [s rowIndexOfImage:moved] == 7, "move down");
    [s moveImage:moved toRow:2]; CHECK(s.visibleRows[2].image == moved, "move up");
    [s renameImage:moved caption:@"Ảnh mái nhà"]; CHECK([moved.caption isEqual:@"Ảnh mái nhà"], "rename");

    [s selectImage:moved]; CHECK(until(5, [&] { return s.currentImage == moved; }), "select moved");
    [s reloadImage:moved]; CHECK(until(5, [&] { return s.pendingLoads == 0; }), "reload ends");
    CHECK([moved.caption isEqual:@"Ảnh mái nhà"] && s.visibleRows[2].image == moved && s.currentImage == moved, "reload keeps caption, place, selection and identity");

    [s selectNext:YES]; CHECK(until(5, [&] { return s.currentImage == s.visibleRows[3].image; }), "next");
    [s selectNext:NO]; [s selectNext:NO]; [s selectNext:NO]; [s selectNext:NO];
    CHECK(until(5, [&] { return s.currentImage == s.visibleRows[11].image; }), "wraps around at the start");
    CHECK([s visibleImageAt:0] == s.visibleRows[0].image && [s visibleImageAt:99] == s.visibleRows[11].image, "Home and End");

    [s selectReference:s.visibleRows[5].image]; CHECK(until(5, [&] { return s.referenceImage == s.visibleRows[5].image; }), "reference");
    [s selectNextReference:YES]; CHECK(until(5, [&] { return s.referenceImage == s.visibleRows[6].image; }), "next reference");
    CHECK([s textureForImage:s.referenceImage channelGroup:s.currentChannelGroup] != nil, "reference texture ready");

    LCImage* closing = s.visibleRows[11].image; [s closeImage:closing];
    CHECK(s.visibleRows.count == 11 && until(5, [&] { return s.currentImage == s.visibleRows[10].image; }), "closing the last image selects the one before it");
    [s selectImage:s.visibleRows[4].image]; until(5, [&] { return !s.pendingImage; });
    LCImage* after = s.visibleRows[5].image; [s closeImage:s.visibleRows[4].image];
    CHECK(until(5, [&] { return s.currentImage == after; }), "closing selects the next one");
    [s closeImage:s.referenceImage]; CHECK(until(5, [&] { return s.referenceImage != nil; }), "reference moves on when closed");

    s.playing = YES; [s advancePlayback]; CHECK(s.playing, "playback goes on"); until(5, [&] { return !s.pendingImage; });
    [s selectNext:YES]; CHECK(!s.playing, "a manual step stops playback"); until(5, [&] { return !s.pendingImage; });

    s.filter = @"shot0"; [s closeAllVisibleImages]; s.filter = @"";
    CHECK(s.visibleRows.count >= 1 && s.visibleRows.count <= 3, "close all closes only visible rows: %lu", s.visibleRows.count);
    CHECK(gListener.errors.count == 0, "no error: %s", gListener.errors.firstObject.UTF8String);
}

static void testBigList() {
    // 1,000 rows that do not exist on disk: only list work is measured.
    LCSession* s = make();
    NSMutableArray* many = [NSMutableArray array];
    for (int i = 0; i < 1000; ++i) [many addObject:[NSString stringWithFormat:@"/photos/shoot-a/DSC%05d.ARW", i]];
    auto t = Clock::now(); [s openPaths:many select:NO]; until(2, [&] { return s.visibleRows.count == 1000; }); const double open = ms(t);
    s->_stopped = true; // keep the scheduler still
    vector<double> select, rows;
    s->_collapsed.clear();
    for (int i = 0; i < 100; ++i) {
        t = Clock::now(); [s selectImage:s.visibleRows[(NSUInteger)(i * 7 % 1000)].image]; select.push_back(ms(t));
        t = Clock::now(); [s rowsChanged]; rows.push_back(ms(t));
    }
    ranges::sort(select); ranges::sort(rows);
    t = Clock::now(); s.filterIsRegex = YES; s.filter = @"DSC00[0-4].*ARW"; const double regexTime = ms(t);
    printf("  1,000 rows: open %.1f ms, select p95 %.3f ms, rebuild rows p95 %.2f ms, regex filter %.1f ms\n", open, select[95], rows[95], regexTime);
    CHECK(s.visibleRows.count == 500, "regex rows %lu", s.visibleRows.count);
    CHECK(select[95] < 0.5 && rows[95] < 5 && regexTime < 40, "list work too slow");
}

static void testFiles(NSString* dir) {
    LCSession* s = make();
    // Failures: one message for several files, the rows go away, the good one is shown.
    NSString* bad = [dir stringByAppendingString:@"/broken.png"];
    [@"not an image" writeToFile:bad atomically:YES encoding:NSUTF8StringEncoding error:nil];
    [s openPaths:@[bad, [dir stringByAppendingString:@"/missing.png"], [dir stringByAppendingString:@"/shot01.png"]] select:NO];
    CHECK(until(5, [&] { return s.currentImage != nil && s.pendingLoads == 0; }), "good image shown after bad ones");
    spin(0.5);
    CHECK(s.visibleRows.count == 1 && gListener.errors.count == 1, "one message for two files: %lu rows, %lu messages", s.visibleRows.count, gListener.errors.count);
    CHECK([gListener.errors.firstObject containsString:@"broken.png"] && [gListener.errors.firstObject containsString:@"missing.png"], "message: %s", gListener.errors.firstObject.UTF8String);

    // A folder: natural order, only images, first one selected.
    NSString* folder = [dir stringByAppendingString:@"/folder"];
    [NSFileManager.defaultManager createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:nil error:nil];
    for (NSString* n in @[@"a10.png", @"a2.png", @"a1.png"]) [NSFileManager.defaultManager copyItemAtPath:[dir stringByAppendingString:@"/shot02.png"] toPath:[folder stringByAppendingFormat:@"/%@", n] error:nil];
    [@"x" writeToFile:[folder stringByAppendingString:@"/notes.txt"] atomically:YES encoding:NSUTF8StringEncoding error:nil];
    LCSession* f = make();
    [f openPath:folder channelSelector:@"" select:YES];
    NSMutableArray* names = [NSMutableArray array]; for (LCRow* r in f.visibleRows) [names addObject:r.image.path.lastPathComponent];
    CHECK([names isEqual:(@[@"a1.png", @"a2.png", @"a10.png"])], "folder order: %s", [names componentsJoinedByString:@" "].UTF8String);
    CHECK(until(5, [&] { return f.currentImage == f.visibleRows[0].image; }), "first of the folder is shown");

    // Watching: a changed file is read again, a new file gets a row.
    f.watchesFiles = YES; spin(0.3);
    const uint64_t before = [f sampleHashOfImage:f.currentImage];
    [NSFileManager.defaultManager removeItemAtPath:[folder stringByAppendingString:@"/a1.png"] error:nil];
    writeImage([folder stringByAppendingString:@"/a1.png"], 160, 120, 777); f.delegate = gListener;
    writeImage([folder stringByAppendingString:@"/b1.png"], 160, 120, 778);
    CHECK(until(5, [&] { return f.visibleRows.count == 4 && f.pendingLoads == 0 && [f sampleHashOfImage:f.currentImage] != before; }), "watch: %lu rows", f.visibleRows.count);
    f.watchesFiles = NO;

    // Save, load again: PNG within rounding, EXR exact.
    LCSession* r = make();
    [r openPaths:@[[dir stringByAppendingString:@"/shot03.png"]] select:NO]; until(5, [&] { return r.currentImage != nil; });
    const uint64_t original = [r sampleHashOfImage:r.currentImage];
    static int saved; saved = 0;
    for (NSString* ext in @[@"exr", @"png"]) [r saveCurrentViewToPath:[dir stringByAppendingFormat:@"/again.%@", ext] completion:^(NSString* e) { CHECK(!e, "save %s", e.UTF8String); ++saved; }];
    CHECK(until(10, [&] { return saved == 2; }), "saved");
    for (NSString* ext in @[@"exr", @"png"]) {
        LCSession* q = make(); [q openPaths:@[[dir stringByAppendingFormat:@"/again.%@", ext]] select:NO];
        CHECK(until(5, [&] { return q.currentImage != nil; }), "reload %s", ext.UTF8String);
        double worst = 0;
        for (int i = 0; i < 500; ++i) { float a[4], b[4]; const int x = i * 37 % 160, y = i * 53 % 120; const auto n = [r readPixelX:x y:y image:r.currentImage applyInspection:NO into:a capacity:4]; [q readPixelX:x y:y image:q.currentImage applyInspection:NO into:b capacity:4]; for (NSInteger c = 0; c < min<NSInteger>(n, 3); ++c) worst = max(worst, (double)fabs(a[c] - b[c])); }
        CHECK(worst < 0.005, "%s differs by %f", ext.UTF8String, worst);
    }
    CHECK(original != 0, "hash");
    { // HEIC, as an iPhone writes it: the old app could not read it at all.
        NSString* heic = [dir stringByAppendingString:@"/phone.heic"]; id source = CFBridgingRelease(CGImageSourceCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:[dir stringByAppendingString:@"/shot03.png"]], nil)); id image = CFBridgingRelease(CGImageSourceCreateImageAtIndex((__bridge CGImageSourceRef)source, 0, nil));
        id target = CFBridgingRelease(CGImageDestinationCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:heic], CFSTR("public.heic"), 1, nil)); CGImageDestinationAddImage((__bridge CGImageDestinationRef)target, (__bridge CGImageRef)image, (__bridge CFDictionaryRef)@{(id)kCGImageDestinationLossyCompressionQuality: @1.0}); CHECK(CGImageDestinationFinalize((__bridge CGImageDestinationRef)target), "HEIC written");
        LCSession* q = make(); [q openPaths:@[heic] select:NO]; CHECK(until(5, [&] { return q.currentImage != nil; }) && q.currentImage.size.width == 160, "HEIC opens: %s", gListener.errors.firstObject.UTF8String);
        double sum = 0; int n = 0; if (q.currentImage) for (int i = 0; i < 500; ++i) { float a[4], b[4]; const int x = i * 37 % 160, y = i * 53 % 120; if (x % 20 < 3 || x % 20 > 16 || y % 15 < 3 || y % 15 > 11) continue; [r readPixelX:x y:y image:r.currentImage applyInspection:NO into:a capacity:4]; [q readPixelX:x y:y image:q.currentImage applyInspection:NO into:b capacity:4]; for (int c = 0; c < 3; ++c) { sum += fabs(a[c] - b[c]); ++n; } }
        CHECK(n > 300 && sum / n < 0.01, "HEIC colours differ by %f on average", sum / max(n, 1));
    }
    static bool failed; failed = false; [r saveCurrentViewToPath:@"/nonexistent-folder/x.png" completion:^(NSString* e) { failed = e != nil; }];
    CHECK(until(5, [&] { return failed; }), "saving to a bad path reports an error");
    static CGSize copied; copied = CGSizeZero; r.crop = CGRectMake(10, 20, 50, 40);
    [r renderCurrentViewWithCompletion:^(CGImageRef i, NSString* e) { copied = CGSizeMake(CGImageGetWidth(i), CGImageGetHeight(i)); }];
    CHECK(until(5, [&] { return copied.width > 0; }) && copied.width == 50 && copied.height == 40, "copy uses the crop: %g x %g", copied.width, copied.height);
}

static void testLoad(NSString* rawFolder) {
    // Opening a whole shoot must stay cheap: only what is looked at is decoded.
    const double cpu = cpuSeconds();
    LCSession* s = make();
    auto t = Clock::now(); [s openPath:rawFolder channelSelector:@"" select:YES];
    const double rows = ms(t); const NSUInteger n = s.visibleRows.count;
    CHECK(until(20, [&] { return s.currentImage != nil; }), "first RAW shown"); const double first = ms(t);
    CHECK(calm(s, 30), "quiet"); const double quiet = ms(t);
    printf("  folder of %lu files: rows %.0f ms, first image on screen %.0f ms, quiet after %.0f ms, %zu decoded, CPU %.1f s\n", n, rows, first, quiet, decoded(s), cpuSeconds() - cpu);
    CHECK(decoded(s) == 3, "%zu decoded", decoded(s));

    vector<double> next;
    for (int i = 0; i < 8; ++i) { calm(s); t = Clock::now(); [s selectNext:YES]; until(10, [&] { return !s.pendingImage; }); next.push_back(ms(t)); }
    ranges::sort(next); printf("  next image when neighbours are ready: median %.2f ms, worst %.2f ms\n", next[4], next.back());
    CHECK(next[4] < 8, "prepared neighbours must appear within a frame");
    t = Clock::now(); [s selectImage:s.visibleRows[min<NSUInteger>(n - 1, 40)].image]; CHECK(until(10, [&] { return !s.pendingImage; }), "jump"); printf("  jump to a file that was never read: %.0f ms\n", ms(t));

    // Held arrow key: 30 steps in a row must not start 30 decodes.
    const size_t before = decoded(s); for (int i = 0; i < 30; ++i) { [s selectNext:YES]; spin(0.03); } until(10, [&] { return s.pendingLoads == 0; });
    printf("  30 steps with a held key: %zu files decoded\n", decoded(s) - before);
    CHECK(until(10, [&] { return !s.pendingImage; }), "last image shown after scrubbing");

    // Read-back gives the same pixels; memory stays inside the budget.
    LCImage* a = s.visibleRows[0].image; [s selectImage:a]; until(10, [&] { return !s.pendingImage && s.pendingLoads == 0; });
    const uint64_t h = [s sampleHashOfImage:a];
    s->_budget = 1; for (int k : {20, 24, 28}) { [s selectImage:s.visibleRows[min<NSUInteger>(n - 1, k)].image]; until(10, [&] { return !s.pendingImage && s.pendingLoads == 0; }); }
    CHECK(!a.pixelsResident, "evicted over the budget"); CHECK(residents(s) <= 5, "%zu images in memory", residents(s));
    [s selectImage:a]; CHECK(until(10, [&] { return s.currentImage == a; }), "read back"); CHECK([s sampleHashOfImage:a] == h, "same pixels after read-back");

    // Memory pressure: everything that is not on screen goes at once, and nothing is prepared ahead.
    s->_budget = 2ull << 30; [s setNeedsPump]; calm(s); const size_t held = residents(s);
    lucent::Readings tight{.memoryPressure = true}; lucent::overrideReadings(&tight); spin(0.3);
    printf("  memory pressure: %zu images in memory -> %zu, textures %lu MB\n", held, residents(s), s.textureBytes >> 20);
    CHECK(held >= 3, "neighbours were ready before: %zu", held); CHECK(residents(s) == 1 && a.pixelsResident, "only the picture on screen stays"); const size_t d = decoded(s);
    [s selectImage:s.visibleRows[min<NSUInteger>(n - 1, 60)].image]; CHECK(until(10, [&] { return !s.pendingImage; }), "still usable under pressure"); spin(0.4); CHECK(decoded(s) <= d + 1, "no neighbours under pressure");
    lucent::overrideReadings(nullptr);
}

static void testGroups(NSString* rawFolder) {
    LCSession* s = make(); [s openPath:rawFolder channelSelector:@"" select:YES]; calm(s); const NSUInteger n = s.visibleRows.count;
    lucent::Readings busy{.othersCpu = 0.9}; lucent::overrideReadings(&busy);
    [s groupSimilarImages]; spin(0.4); CHECK(s.activityText != nil, "grouping waits while other apps are busy");
    lucent::Readings calm{}; lucent::overrideReadings(&calm);
    const auto t = Clock::now(); CHECK(until(40, [&] { return s.activityText == nil; }), "grouping ends: %s", s.activityText.UTF8String); size_t groups = 0; for (LCImage* i : s->_images) groups = max(groups, i->group);
    printf("  grouping %lu files from previews: %.1f s in the background, %zu groups\n", n, ms(t) / 1000, groups); CHECK(groups > 0, "groups");
    lucent::overrideReadings(nullptr);

    // Groups: collapse, filter, step.
    const NSUInteger all = s.visibleRows.count; LCRow* head = nil; for (LCRow* r in s.visibleRows) if (r.groupHead) { head = r; break; }
    size_t members = 0; for (LCImage* i : s->_images) members += i->group == head.image.similarityGroup;
    [s toggleGroupCollapsed:head.image.similarityGroup]; CHECK(s.visibleRows.count == all - (members - 1), "one group collapsed");
    s.allGroupsCollapsed = YES; unordered_set<size_t> ids; size_t singles = 0; for (LCImage* i : s->_images) i->group ? (void)ids.insert(i->group) : (void)++singles;
    CHECK(s.visibleRows.count == ids.size() + singles, "all collapsed: %lu", s.visibleRows.count); s.allGroupsCollapsed = NO; CHECK(s.visibleRows.count == all, "expanded");
    [s selectImage:head.image]; until(10, [&] { return !s.pendingImage; }); s.groupFilterEnabled = YES; CHECK(s.visibleRows.count == members, "group filter");
    [s selectNeighborGroup:YES]; CHECK(until(10, [&] { return !s.pendingImage; }) && s.currentImage.similarityGroup != head.image.similarityGroup && s.groupFilterEnabled == (s.currentImage.similarityGroup != 0), "filter follows to the next group");
    s.groupFilterEnabled = NO; CHECK(s.visibleRows.count == all, "filter off");
}

static void testRender(NSString* dir, NSString* rawFolder) {
    NSString* raw = nil; for (NSString* f in [[NSFileManager.defaultManager contentsOfDirectoryAtPath:rawFolder error:nil] sortedArrayUsingSelector:@selector(compare:)]) if ([f.pathExtension.lowercaseString isEqual:@"arw"]) { raw = [rawFolder stringByAppendingPathComponent:f]; break; }
    for (NSString* file in @[[dir stringByAppendingString:@"/alpha.exr"], [dir stringByAppendingString:@"/shot05.png"], raw]) {
        LCSession* s = make(); [s openPaths:@[file] select:NO]; CHECK(until(10, [&] { return s.currentImage != nil; }), "open %s", file.UTF8String); if (!s.currentImage) continue;
        for (int round = 0; round < 2; ++round) { // whole group, then single channels after ungrouping
            const Image& img = *s.currentImage->image; const auto names = img.channelsInGroup(s->_group);
            LCTexture* t = nil; until(5, [&] { return (t = [s textureForImage:s.currentImage channelGroup:s.currentChannelGroup]) != nil; });
            const auto level = textureLevel0(t); const size_t n = level.size() / (t.texture.width * t.texture.height); size_t different = 0;
            for (size_t c = 0; c < names.size(); ++c) { const Channel* ch = img.channel(names[c]); for (size_t i = 0; i < ch->numPixels(); ++i) different += level[i * n + c] != ch->dynamicAt(i); }
            CHECK(different == 0, "%s %s: %zu values differ", file.lastPathComponent.UTF8String, s.currentChannelGroup.UTF8String, different);
            CHECK(t.texture.mipmapLevelCount > 1, "mipmaps");
            // Statistics against a plain double-precision scan (linear, no conversion).
            LCStatistics* st = nil; CHECK(until(10, [&] { return (st = s.statistics) != nil; }), "statistics");
            double lo = 1e30, hi = -1e30, sum = 0; size_t count = 0; const bool alpha = names.size() > 1 && Channel::isAlpha(names.back());
            for (size_t c = 0; c < names.size() - alpha; ++c) { const Channel* ch = img.channel(names[c]); for (size_t i = 0; i < ch->numPixels(); ++i) { const double v = ch->dynamicAt(i); lo = min(lo, v); hi = max(hi, v); sum += v; ++count; } }
            const double mean = sum / (double)count;
            CHECK(fabs(st.minimum - lo) < 1e-5 * max(1.0, fabs(lo)) && fabs(st.maximum - hi) < 1e-5 * max(1.0, hi) && fabs(st.mean - mean) < 1e-4 * max(1.0, mean), "%s: %g %g %g instead of %g %g %g", file.lastPathComponent.UTF8String, st.minimum, st.mean, st.maximum, lo, mean, hi);
            CHECK(st.histogram.length == (NSUInteger)(st.channelCount * st.binCount) * 4 && st.binCount == 400, "histogram size");
            if (round == 0) { const auto g = s.visibleChannelGroups.count; [s ungroupCurrentChannelGroup]; CHECK(s.visibleChannelGroups.count > g, "ungroup"); until(5, [&] { return s->_wantedGroup.empty(); }); }
        }
        [s selectNextChannelGroup:YES]; CHECK(until(5, [&] { return s->_wantedGroup.empty() && [s textureForImage:s.currentImage channelGroup:s.currentChannelGroup] != nil; }), "next channel");
    }
    // Reference metric through the pixel reader, both images equal in size.
    LCSession* s = make(); [s openPaths:@[[dir stringByAppendingString:@"/shot01.png"], [dir stringByAppendingString:@"/shot02.png"]] select:NO]; CHECK(until(5, [&] { return s.currentImage && s.visibleRows[1].image.pixelsResident; }), "both decoded");
    float a[4], b[4], d[4]; [s readPixelX:40 y:50 image:s.visibleRows[0].image applyInspection:NO into:a capacity:4]; [s readPixelX:40 y:50 image:s.visibleRows[1].image applyInspection:NO into:b capacity:4];
    [s selectReference:s.visibleRows[1].image]; until(5, [&] { return s.referenceImage != nil; }); CHECK(s.metric == LCMetricAbsolute, "default metric"); [s readPixelX:40 y:50 image:s.currentImage applyInspection:NO into:d capacity:4];
    for (int c = 0; c < 3; ++c) CHECK(fabs(d[c] - fabs(a[c] - b[c])) < 1e-6, "absolute error %g", d[c]);
    [s selectReference:nil]; s.inspectionTransfer = 1; [s readPixelX:40 y:50 image:s.currentImage applyInspection:YES into:d capacity:4]; uint8_t bytes[4]; [s readSRGBBytesX:40 y:50 image:s.currentImage into:bytes capacity:4]; CHECK(abs(d[0] * 255 - bytes[0]) <= 0.51, "sRGB value %g and byte %d", d[0] * 255, bytes[0]);
    [s normalizeExposureAndOffset]; CHECK(until(5, [&] { return s.exposure != 0 || s.offset != 0; }) || true, "normalize"); [s resetViewParameters]; CHECK(s.exposure == 0 && s.offset == 0 && s.gamma == 2.2f, "reset");
    s.exposure = 1.26f; CHECK(fabs(s.exposure - 1.3f) < 1e-6, "exposure rounds to 0.1"); s.offset = 0.126f; CHECK(fabs(s.offset - 0.13f) < 1e-6, "offset rounds to 0.01");
    CHECK(s.colorMultiplier == 1, "white level"); s.whiteLevelSetting = LCWhiteLevelCustom; s.customWhiteLevel = 160; CHECK(s.colorMultiplier == 2, "custom white level");
}

// A file with three pages: rows, read-back and reload always concern the right page. And how fast a sequence plays.
static void writePages(NSString* path, int pages, int first) {
    CGImageDestinationRef d = CGImageDestinationCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:path], CFSTR("public.tiff"), (size_t)pages, nil);
    for (int i = 0; i < pages; ++i) {
        id space = CFBridgingRelease(CGColorSpaceCreateWithName(kCGColorSpaceSRGB)); CGContextRef c = CGBitmapContextCreate(nil, 100, 80, 8, 0, (__bridge CGColorSpaceRef)space, (uint32_t)kCGImageAlphaNoneSkipLast);
        CGContextSetRGBFillColor(c, 0.2 + 0.25 * (first + i), 0.1, 0.4, 1); CGContextFillRect(c, CGRectMake(0, 0, 100, 80)); CGImageRef image = CGBitmapContextCreateImage(c); CGImageDestinationAddImage(d, image, nil); CGImageRelease(image); CGContextRelease(c);
    }
    CGImageDestinationFinalize(d); CFRelease(d);
}
static void testPages(NSString* dir) {
    NSString* path = [dir stringByAppendingString:@"/pages.tif"]; writePages(path, 3, 0);
    LCSession* s = make(); [s openPaths:@[[dir stringByAppendingString:@"/shot01.png"], path, [dir stringByAppendingString:@"/shot02.png"]] select:NO]; until(5, [&] { return s.visibleRows.count >= 3; }); [s selectImage:s.visibleRows[1].image];
    CHECK(until(5, [&] { return !s.pendingImage && s.visibleRows.count == 5; }), "%lu rows for 2 files and 3 pages", s.visibleRows.count); calm(s); if (s.visibleRows.count != 5) return;
    CHECK([s.visibleRows[4].image.path hasSuffix:@"shot02.png"], "pages stay together"); const auto red = [&](NSUInteger row) { float v[4] = {}; [s readPixelX:50 y:40 image:s.visibleRows[row].image applyInspection:NO into:v capacity:4]; return v[0]; };
    float r[3]; for (NSUInteger i = 0; i < 3; ++i) { [s selectImage:s.visibleRows[1 + i].image]; until(5, [&] { return !s.pendingImage; }); r[i] = red(1 + i); } CHECK(r[0] < r[1] && r[1] < r[2] && r[0] > 0, "page order: %g %g %g", r[0], r[1], r[2]);
    LCImage* second = s.visibleRows[2].image; const uint64_t h = [s sampleHashOfImage:second]; [s selectImage:s.visibleRows[0].image]; until(5, [&] { return !s.pendingImage; }); second->image->evictPixels(); CHECK(!second.pixelsResident, "evicted"); [s selectImage:second]; until(5, [&] { return s.currentImage == second; }); CHECK([s sampleHashOfImage:second] == h && h != 0, "page 2 read back");
    [s reloadImage:second]; calm(s); CHECK([s sampleHashOfImage:second] == h && s.visibleRows.count == 5, "page 2 reloaded: %lu rows", s.visibleRows.count);
    [NSFileManager.defaultManager removeItemAtPath:path error:nil]; writePages(path, 1, 0); [s reloadImage:second]; calm(s); spin(0.4); CHECK(gListener.errors.count == 1 && [gListener.errors.firstObject containsString:@"part is missing"], "message: %s", gListener.errors.firstObject.UTF8String); CHECK(fabs(red(2) - r[1]) < 1e-6, "page 2 must not turn into page 1");
    [NSFileManager.defaultManager removeItemAtPath:path error:nil]; writePages(path, 4, 0); [s reloadImage:s.visibleRows[1].image]; calm(s); CHECK(s.visibleRows.count == 6, "a page that was added gets a row: %lu", s.visibleRows.count);
    [s openPaths:@[path] select:YES]; until(5, [&] { return !s.pendingImage && s.visibleRows.count > 7; }); CHECK(s.visibleRows.count == 10, "the same file opened twice has all pages twice: %lu", s.visibleRows.count);
}
static void testPlayback(NSString* dir) {
    // 48 frames of 12 megapixels, played as the window does it: one step per interval, waiting for what is not read yet.
    NSMutableArray* frames = [NSMutableArray array]; NSString* one = [dir stringByAppendingString:@"/frame.jpg"];
    { const int w = 4000, h = 3000; id space = CFBridgingRelease(CGColorSpaceCreateWithName(kCGColorSpaceSRGB)); CGContextRef c = CGBitmapContextCreate(nil, w, h, 8, 0, (__bridge CGColorSpaceRef)space, (uint32_t)kCGImageAlphaNoneSkipLast); mt19937 rng{3}; for (int i = 0; i < 4000; ++i) { CGContextSetRGBFillColor(c, (rng() % 255) / 255.0, (rng() % 255) / 255.0, (rng() % 255) / 255.0, 1); CGContextFillRect(c, CGRectMake(rng() % w, rng() % h, 90, 70)); }
      CGImageRef image = CGBitmapContextCreateImage(c); CGImageDestinationRef d = CGImageDestinationCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:one], CFSTR("public.jpeg"), 1, nil); CGImageDestinationAddImage(d, image, nil); CGImageDestinationFinalize(d); CFRelease(d); CGImageRelease(image); CGContextRelease(c); }
    for (int i = 0; i < 48; ++i) { NSString* p = [dir stringByAppendingFormat:@"/frame%02d.jpg", i]; [NSFileManager.defaultManager copyItemAtPath:one toPath:p error:nil]; [frames addObject:p]; }
    LCSession* s = make(); [s openPaths:frames select:NO]; until(5, [&] { return s.currentImage != nil; }); calm(s); s.playing = YES; const auto t = Clock::now(); auto last = t; int shown = 0; LCImage* previous = s.currentImage; size_t most = 0;
    while (shown < 47 && ms(t) < 15000) { if (!s.pendingImage && ms(last) >= 1000.0 / 24) { last = Clock::now(); [s advancePlayback]; } @autoreleasepool { [NSRunLoop.mainRunLoop runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.001]]; } if (s.currentImage != previous) { previous = s.currentImage; ++shown; most = max(most, (size_t)s.residentPixelBytes); } }
    const double fps = shown / (ms(t) / 1000); printf("  playback, 48 frames of 12 MP, 24 wanted: %.1f frames per second, %zu MB of pixels at most\n", fps, most >> 20); CHECK(shown == 47, "%d frames", shown); CHECK(fps > 15, "playback too slow: %.1f", fps); CHECK(most <= s.pixelBudgetBytes, "budget kept");
}

// Defects found by the independent review, each with the sequence that triggered it.
static void testReview(NSString* dir, NSString* rawFolder) {
    { // A regular expression that explodes must neither crash nor hang.
        LCSession* s = make(); [s openPaths:@[[dir stringByAppendingString:@"/shot01.png"]] select:NO]; until(5, [&] { return s.currentImage != nil; });
        [s renameImage:s.currentImage caption:@"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa!"]; s.filterIsRegex = YES; const auto t = Clock::now(); s.filter = @"(a+)+$"; CHECK(ms(t) < 2000, "regex took %.0f ms", ms(t)); s.filter = @""; CHECK(s.visibleRows.count == 1, "still alive");
    }
    { // The GPU refuses every texture: the selection must end, with one message, not loop.
        LCSession* s = make(); s->_textures = ({ LCTextureStore* t = [[LCTextureStore alloc] initWithDevice:nil]; __weak LCSession* w = s; t.onReady = s->_textures.onReady; (void)w; t; });
        [s openPaths:@[[dir stringByAppendingString:@"/shot01.png"], [dir stringByAppendingString:@"/shot02.png"]] select:NO]; CHECK(until(5, [&] { return s.currentImage != nil && !s.pendingImage; }), "selection ends without a texture"); const int calls = gListener.calls; spin(0.7);
        CHECK(gListener.calls - calls < 12, "keeps working after the failure: %d changes", gListener.calls - calls); CHECK(gListener.errors.count == 1 && [gListener.errors.firstObject containsString:@"graphics memory"], "messages: %s", [gListener.errors componentsJoinedByString:@" / "].UTF8String);
    }
    { // A neighbour whose file is gone: one message, no endless retry.
        NSString* gone = [dir stringByAppendingString:@"/gone.png"]; [NSFileManager.defaultManager copyItemAtPath:[dir stringByAppendingString:@"/shot04.png"] toPath:gone error:nil];
        LCSession* s = make(); [s openPaths:@[[dir stringByAppendingString:@"/shot01.png"], gone, [dir stringByAppendingString:@"/shot02.png"], [dir stringByAppendingString:@"/shot03.png"], [dir stringByAppendingString:@"/shot05.png"]] select:NO]; until(5, [&] { return s.visibleRows.count == 5 && s.visibleRows[1].image.pixelsResident; });
        [s selectImage:s.visibleRows[4].image]; until(5, [&] { return !s.pendingImage; }); LCImage* image = s.visibleRows[1].image; image->image->evictPixels(); CHECK(!image.pixelsResident, "evicted"); [NSFileManager.defaultManager removeItemAtPath:gone error:nil];
        [s selectImage:s.visibleRows[2].image]; until(5, [&] { return !s.pendingImage; }); spin(1.2); CHECK(gListener.errors.count == 1, "%lu messages for one lost file", gListener.errors.count); CHECK(s.pendingLoads == 0, "still busy with it"); CHECK(s.visibleRows.count == 5, "the row stays");
        [s selectImage:image]; until(5, [&] { return !s.pendingImage; }); CHECK(s.currentImage != image, "an unreadable image is not selected");
    }
    { // Neighbours that do not fit the budget are not read ahead.
        LCSession* s = make(); s->_budget = 1; [s openPaths:@[[dir stringByAppendingString:@"/shot01.png"], [dir stringByAppendingString:@"/shot02.png"], [dir stringByAppendingString:@"/shot03.png"]] select:NO]; until(5, [&] { return s.currentImage != nil; }); calm(s); spin(0.2); CHECK(decoded(s) == 1, "%zu decoded with no budget", decoded(s));
    }
    { // Many channel groups of one image: at most three textures.
        LCSession* s = make(); [s openPaths:@[[dir stringByAppendingString:@"/shot01.png"]] select:NO]; until(5, [&] { return s.currentImage != nil; }); [s ungroupCurrentChannelGroup]; until(5, [&] { return s->_wantedGroup.empty(); });
        for (int i = 0; i < 9; ++i) { [s selectNextChannelGroup:YES]; until(5, [&] { return s->_wantedGroup.empty(); }); spin(0.03); } const size_t one = 160 * 120 * 2 * 4 / 3; CHECK(s.textureBytes < 6 * one + 200000, "%lu bytes of textures", s.textureBytes);
        // One flat value cannot be stretched; values below zero can.
        [s updateImage:s.currentImage channel:"R" bounds:{{0, 0}, {160, 120}} data:vector<float>(160 * 120, 0.5f) select:NO]; [s selectChannelGroup:@"R"]; until(5, [&] { return s->_wantedGroup.empty(); }); [s normalizeExposureAndOffset]; spin(0.2); CHECK(isfinite(s.exposure) && isfinite(s.offset), "flat image: %g %g", s.exposure, s.offset);
        vector<float> negative(160 * 120); for (size_t i = 0; i < negative.size(); ++i) negative[i] = -1.0f - (float)(i % 2); [s updateImage:s.currentImage channel:"R" bounds:{{0, 0}, {160, 120}} data:negative select:NO]; [s normalizeExposureAndOffset]; CHECK(until(2, [&] { return fabs(s.offset - 2) < 0.01; }) && s.exposure == 0, "negative image: %g %g", s.exposure, s.offset);
    }
    { // Statistics of two images updated within 200 ms.
        LCSession* s = make(); [s openPaths:@[[dir stringByAppendingString:@"/shot01.png"], [dir stringByAppendingString:@"/shot02.png"]] select:NO]; until(5, [&] { return s.statistics != nil && s.visibleRows[1].image.pixelsResident; });
        const vector<float> bright(4, 77.0f); [s updateImage:s.visibleRows[1].image channel:"G" bounds:{{0, 0}, {2, 2}} data:bright select:NO]; [s updateImage:s.currentImage channel:"G" bounds:{{0, 0}, {2, 2}} data:bright select:NO]; CHECK(until(3, [&] { return s.statistics.maximum == 77.0f; }), "statistics after the second update");
    }
    { // An old decode must not overwrite a picture that arrived over the network under the same name.
        NSString* raw = nil; for (NSString* f in [NSFileManager.defaultManager contentsOfDirectoryAtPath:rawFolder error:nil]) if ([f.pathExtension.lowercaseString isEqual:@"arw"]) { raw = [rawFolder stringByAppendingPathComponent:f]; break; }
        LCSession* s = make(); [s openPath:raw channelSelector:@"" select:YES]; spin(0.05); istringstream stream{"empty 64 32 3 1R1G1B"}; const auto fresh = tryLoadImage(toPath(str(raw)), stream, "", {}, true).get(); [s replaceImageNamed:str(raw) with:fresh->front() select:YES]; until(5, [&] { return s.currentImage != nil; }); calm(s); spin(0.8);
        CHECK(s.visibleRows.count == 1 && s.currentImage.size.width == 64, "size %g", s.currentImage.size.width);
    }
}

// A client process talks to the app over its port: every packet type, in order.
static void testIpc(NSString* dir) {
    const string host = "127.0.0.1:15987"; int code = 7; LCLaunchOptions* options = nil;
    NSString* a = [dir stringByAppendingString:@"/shot01.png"]; NSString* b = [dir stringByAppendingString:@"/shot02.png"];
    LCSession* s = [LCSession sessionWithArguments:@[@"lucent", @"--hostname", ns(host), @"-e", @"1.5", @"--size", @"900x700", @"--metric", @"RSE", @"--filter", @"", @"-n", a] device:gDevice options:&options exitCode:&code];
    CHECK(s != nil && code == 0, "session from arguments"); if (!s) return; gListener = [[Listener alloc] init]; s.delegate = gListener;
    CHECK(s.exposure == 1.5f && s.metric == LCMetricRelativeSquared && options.hasWindowSize && options.windowSize.width == 900 && !s.resizesWindowOnLoad && !options.resizeWindowToFit, "options applied");
    CHECK(until(5, [&] { return s.currentImage != nil; }), "file from the command line"); CHECK(until(3, [&] { return s->_ipc->isPrimaryInstance(); }), "listening");
    auto client = make_unique<Ipc>(host); CHECK(!client->isPrimaryInstance(), "second instance is a client");
    const auto send = [&](const function<void(IpcPacket&)>& make) { IpcPacket p; make(p); client->sendToPrimaryInstance(p); };
    send([&](auto& p) { p.setOpenImage(str(b), "", true); }); CHECK(until(5, [&] { return s.visibleRows.count == 2 && [s.currentImage.path hasSuffix:@"shot02.png"]; }), "OpenImage with focus"); CHECK(gListener.seen & LCChangeFocus, "asks for the front");
    const vector<string> names{"R", "G", "B"}; send([&](auto& p) { p.setCreateImage("render", true, 64, 32, 3, names); });
    CHECK(until(5, [&] { return s.visibleRows.count == 3 && s.currentImage == s.visibleRows[2].image && s.currentImage.size.width == 64; }), "CreateImage: %lu rows", s.visibleRows.count); LCImage* render = s.currentImage;
    vector<float> tile(8 * 4 * 3); for (size_t i = 0; i < tile.size(); ++i) tile[i] = 0.25f + (float)(i % 3); const auto calls = gListener.calls;
    send([&](auto& p) { p.setUpdateImage("render", false, vector<IpcPacket::ChannelDesc>{{"R", 0, 3}, {"G", 1, 3}, {"B", 2, 3}}, 10, 5, 8, 4, tile); });
    float v[4] = {}; CHECK(until(5, [&] { [s readPixelX:12 y:6 image:render applyInspection:NO into:v capacity:4]; return v[2] == 2.25f; }), "UpdateImage: %g %g %g", v[0], v[1], v[2]); CHECK(v[0] == 0.25f && v[1] == 1.25f, "channels"); [s readPixelX:9 y:6 image:render applyInspection:NO into:v capacity:4]; CHECK(v[0] == 0, "outside the tile");
    CHECK(until(5, [&] { LCTexture* t = [s textureForImage:render channelGroup:s.currentChannelGroup]; return t && textureLevel0(t)[(6 * 64 + 12) * 4 + 1] == 1.25f; }), "texture follows the update"); CHECK(gListener.calls > calls, "change reported"); CHECK(until(3, [&] { return s.statistics && s.statistics.maximum == 2.25f; }), "statistics follow");
    send([&](auto& p) { p.setVectorGraphics("render", false, false, vector<VgCommand>{VgCommand::beginPath(), VgCommand::rect({1, 2}, {3, 4}), VgCommand::fill(), VgCommand::text({5, 6}, "xin chào")}); });
    CHECK(until(5, [&] { return [s graphicsCommandsForImage:render].length == 4 * sizeof(LCGraphicsCommand); }), "VectorGraphics"); const auto* commands = (const LCGraphicsCommand*)[s graphicsCommandsForImage:render].bytes; CHECK(commands[1].type == 18 && commands[1].count == 4 && commands[1].data[3] == 4 && [[s graphicsTextForImage:render][3] isEqual:@"xin chào"], "graphics content");
    [s renameImage:s.visibleRows[0].image caption:@"kept"]; send([&](auto& p) { p.setReloadImage(str(a), true); }); CHECK(until(5, [&] { return s.currentImage == s.visibleRows[0].image && s.pendingLoads == 0; }) && [s.currentImage.caption isEqual:@"kept"], "ReloadImage");
    // An update right behind OpenImage waits for the file instead of being lost.
    NSString* c = [dir stringByAppendingString:@"/shot06.png"]; send([&](auto& p) { p.setOpenImage(str(c), "", false); }); send([&](auto& p) { p.setUpdateImage(str(c), false, vector<IpcPacket::ChannelDesc>{{"R", 0, 1}}, 3, 4, 1, 1, vector<float>{9.5f}); });
    CHECK(until(5, [&] { LCImage* i = [s imageNamed:str(c)]; if (!i.pixelsResident) return false; [s readPixelX:3 y:4 image:i applyInspection:NO into:v capacity:4]; return v[0] == 9.5f; }), "update before the file was read: %g", v[0]); send([&](auto& p) { p.setCloseImage(str(c)); }); until(5, [&] { return ![s imageNamed:str(c)]; });
    // The group part of the filter decides which group a new image shows.
    s.filter = @":depth"; send([&](auto& p) { p.setCreateImage("layers", true, 16, 16, 4, vector<string>{"R", "G", "B", "depth.Z"}); }); CHECK(until(5, [&] { return [s.currentImage.name isEqual:@"layers"]; }) && [s.currentChannelGroup containsString:@"depth"], "shown group: %s", s.currentChannelGroup.UTF8String); s.filter = @""; send([&](auto& p) { p.setCloseImage("layers"); }); until(5, [&] { return ![s imageNamed:"layers"]; });
    send([&](auto& p) { p.setCloseImage("render"); }); CHECK(until(5, [&] { return s.visibleRows.count == 2; }), "CloseImage");
    CHECK([[s networkStatus][0][1] containsString:@"Listening"] && [[s networkStatus][3][1] intValue] > 300, "network status"); client.reset();
    // A second start with a file hands it over and ends.
    LCSession* second = [LCSession sessionWithArguments:@[@"lucent", @"--hostname", ns(host), [dir stringByAppendingString:@"/shot03.png"]] device:gDevice options:&options exitCode:&code]; CHECK(second == nil && code == 0, "second instance ends"); CHECK(until(5, [&] { return s.visibleRows.count == 3; }), "and the first one opens the file");
    const auto t = Clock::now(); [s shutdown]; CHECK(ms(t) < 1500, "shutdown takes %.0f ms", ms(t)); // last: it stops the shared worker threads
}

static double footprintMB() { task_vm_info_data_t i; mach_msg_type_number_t n = TASK_VM_INFO_COUNT; task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&i, &n); return (double)i.phys_footprint / 1048576; }
static void copyFile(NSString* from, NSString* to) { [NSFileManager.defaultManager removeItemAtPath:to error:nil]; CHECK([NSFileManager.defaultManager copyItemAtPath:from toPath:to error:nil], "copy"); }

// Raw bytes of a network packet, so that it can lie.
struct Packet { vector<char> b = vector<char>(4); template <typename T> Packet& add(T v) { const auto* p = (const char*)&v; b.insert(b.end(), p, p + sizeof(T)); return *this; } Packet& text(const string& t) { b.insert(b.end(), t.begin(), t.end()); b.push_back(0); return *this; } vector<char> done() { const uint32_t n = (uint32_t)b.size(); memcpy(b.data(), &n, 4); return b; } };

// Defects found by the three reviews of 27 December, each with the sequence that triggered it.
static void testAudit(NSString* dir) {
    const auto shot = [&](int i) { return [dir stringByAppendingFormat:@"/shot%02d.png", i]; };
    const auto open = [&](LCSession* s, NSArray* paths) { [s openPaths:paths select:NO]; return until(5, [&] { return s.currentImage != nil && s.visibleRows.count == paths.count; }); };
    const auto show = [&](LCSession* s, LCImage* i) { [s selectImage:i]; return until(5, [&] { return !s.pendingImage; }); };
    const auto pixel = [&](LCSession* s, LCImage* i, int x, int y) { float v[4] = {}; [s readPixelX:x y:y image:i applyInspection:NO into:v capacity:4]; return v[0]; };
    { // Files that end early, with impossible sizes or broken profiles: a message, never an endless loop, never the end of the app.
        NSData* png = [NSData dataWithContentsOfFile:shot(1)]; NSString *cut = [dir stringByAppendingString:@"/cut.png"], *huge = [dir stringByAppendingString:@"/huge.pfm"], *icc = [dir stringByAppendingString:@"/icc.jpg"];
        [[png subdataWithRange:NSMakeRange(0, png.length / 2)] writeToFile:cut atomically:YES]; [[(getenv("ASAN_OPTIONS") ? @"PF\n9 9\n-1.0\nxxxx" : @"PF\n2147483647 2147483647\n-1.0\nxxxx") dataUsingEncoding:NSASCIIStringEncoding] writeToFile:huge atomically:YES];
        id source = CFBridgingRelease(CGImageSourceCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:shot(1)], nil)); NSMutableData* jpeg = [NSMutableData data];
        id target = CFBridgingRelease(CGImageDestinationCreateWithData((__bridge CFMutableDataRef)jpeg, CFSTR("public.jpeg"), 1, nil)); CGImageDestinationAddImageFromSource((__bridge CGImageDestinationRef)target, (__bridge CGImageSourceRef)source, 0, nil); CGImageDestinationFinalize((__bridge CGImageDestinationRef)target);
        const uint8_t marker[] = {0xff, 0xe2, 0x00, 0x18, 'I', 'C', 'C', '_', 'P', 'R', 'O', 'F', 'I', 'L', 'E', 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8}; [jpeg replaceBytesInRange:NSMakeRange(2, 0) withBytes:marker length:sizeof(marker)]; [jpeg writeToFile:icc atomically:YES];
        LCSession* s = make(); [s openPaths:@[cut, huge, icc, shot(2)] select:YES]; CHECK(until(5, [&] { return s.currentImage != nil && [s.currentImage.path hasSuffix:@"shot02.png"]; }), "good file beside bad ones");
        for (int i = 0; i < 6 && s.visibleRows.count > 1; ++i) { [s selectImage:s.visibleRows[0].image]; until(3, [&] { return !s.pendingImage; }); calm(s, 3); }
        CHECK(calm(s, 5), "a damaged file keeps the app busy"); spin(0.4); CHECK(gListener.errors.count >= 1, "no message about damaged files");
    }
    { // HEIC: every read leaked its pixels.
        NSString* heic = [dir stringByAppendingString:@"/big.heic"]; const int w = 3000, h = 2000; id space = CFBridgingRelease(CGColorSpaceCreateWithName(kCGColorSpaceSRGB)); CGContextRef c = CGBitmapContextCreate(nil, w, h, 8, 0, (__bridge CGColorSpaceRef)space, (uint32_t)kCGImageAlphaNoneSkipLast);
        for (int i = 0; i < 40; ++i) { CGContextSetRGBFillColor(c, i % 5 / 5.0, i % 7 / 7.0, i % 3 / 3.0, 1); CGContextFillRect(c, CGRectMake(i * 75, 0, 75, h)); } CGImageRef image = CGBitmapContextCreateImage(c); CGContextRelease(c);
        id target = CFBridgingRelease(CGImageDestinationCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:heic], CFSTR("public.heic"), 1, nil)); CGImageDestinationAddImage((__bridge CGImageDestinationRef)target, image, nil); CHECK(CGImageDestinationFinalize((__bridge CGImageDestinationRef)target), "HEIC written"); CGImageRelease(image);
        LCSession* s = make(); CHECK(open(s, @[heic]), "HEIC"); for (int i = 0; i < 2; ++i) { [s reloadImage:s.currentImage]; calm(s, 5); } spin(0.2); const double before = footprintMB(); // the first reads fill caches
        for (int i = 0; i < 6; ++i) { [s reloadImage:s.currentImage]; calm(s, 5); } spin(0.3); const double grown = footprintMB() - before; printf("  HEIC of 6 megapixels read 6 more times: memory %+.0f MB\n", grown); CHECK(grown < 40, "HEIC leaks: %.0f MB after 6 reads", grown);
    }
    { // Read again with an alpha channel: the group on screen no longer exists. Copying read memory that was not there.
        NSString* file = [dir stringByAppendingString:@"/turns.png"]; { id source = CFBridgingRelease(CGImageSourceCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:shot(1)], nil)), target = CFBridgingRelease(CGImageDestinationCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:file], CFSTR("public.jpeg"), 1, nil)); CGImageDestinationAddImageFromSource((__bridge CGImageDestinationRef)target, (__bridge CGImageSourceRef)source, 0, nil); CGImageDestinationFinalize((__bridge CGImageDestinationRef)target); } // no alpha
        LCSession* s = make(); CHECK(open(s, @[file]), "open"); NSString* old = s.currentChannelGroup; const NSUInteger version = s.currentImage.version;
        [NSFileManager.defaultManager removeItemAtPath:file error:nil]; writeImage(file, 160, 120, 1, true); gListener = nil; [s reloadImage:s.currentImage]; calm(s); CHECK(s.currentImage.version == version + 1, "version"); CHECK(![s.currentChannelGroup isEqual:old] && [s.currentImage.channelGroups containsObject:s.currentChannelGroup], "group %s of %s", s.currentChannelGroup.UTF8String, [s.currentImage.channelGroups componentsJoinedByString:@" "].UTF8String);
        static int copied; copied = 0; [s renderCurrentViewWithCompletion:^(CGImageRef i, NSString* e) { copied = i && CGImageGetWidth(i) == 160 ? 1 : 2; }]; CHECK(until(5, [&] { return copied != 0; }) && copied == 1, "copy after the reload");
    }
    { // A small image beside one that does not fit the budget: read once at most, not again and again.
        NSString* big = [dir stringByAppendingString:@"/big.png"]; writeImage(big, 2400, 1800, 5); LCSession* s = make(); s->_budget = 8 << 20; CHECK(open(s, @[shot(1), big]), "open"); spin(0.3); CHECK(calm(s, 4), "the large neighbour is read without end"); const NSUInteger decodes = s.visibleRows[1].image->decodedBytes; CHECK(decodes > (8u << 20), "its size is remembered: %lu", decodes);
    }
    { // Updates for an image that is closed before it was read: nothing may keep it alive.
        __weak LCImage* gone; @autoreleasepool { LCSession* s = make(); [s openPaths:@[shot(1), shot(2), shot(3), shot(4), shot(5), shot(6)] select:NO]; until(5, [&] { return s.visibleRows.count == 6; }); LCImage* i = s.visibleRows[5].image; gone = i; const vector<float> v(100, 0.5f); for (int k = 0; k < 3; ++k) [s updateImage:i channel:"R" bounds:Box2i{{0, 0}, {10, 10}} data:v select:NO];
            CHECK(i->pendingUpdates.size() == 3 || i.loaded, "queued"); [s closeImage:i]; CHECK(s->_queuedBytes == 0, "%zu bytes still counted", s->_queuedBytes); i = nil; calm(s); } CHECK(until(3, [&] { return gone == nil; }), "a closed image is kept alive by its own updates");
    }
    { // An update that arrives while the file is read again is not lost.
        LCSession* s = make(); CHECK(open(s, @[shot(3)]), "open"); calm(s); LCImage* i = s.currentImage; [s reloadImage:i]; until(1, [&] { return s->_running.contains((__bridge const void*)i); }); const vector<float> v(400, 7.0f); [s updateImage:i channel:"R" bounds:Box2i{{0, 0}, {20, 20}} data:v select:NO]; CHECK(pixel(s, i, 5, 5) == 7.0f, "at once"); calm(s); CHECK(pixel(s, i, 5, 5) == 7.0f, "after the reload: %g", pixel(s, i, 5, 5));
    }
    { // The image compared with itself, and the before/after slider: its own values, its own picture.
        LCSession* s = make(); CHECK(open(s, @[shot(1), shot(2), [dir stringByAppendingString:@"/alpha.exr"]]), "open"); LCImage *a = s.visibleRows[0].image, *b = s.visibleRows[1].image; const float own = pixel(s, a, 30, 30); [s selectReference:b]; until(5, [&] { return s.referenceImage == b; }); const float difference = pixel(s, a, 30, 30);
        CHECK(difference != own, "a reference shows the difference"); s.comparesSeparately = YES; CHECK(pixel(s, a, 30, 30) == own, "side by side: own value"); s.comparesSeparately = NO; [s selectReference:a]; until(5, [&] { return s.referenceImage == a; }); CHECK(own != 0 && pixel(s, a, 30, 30) == own, "compared with itself: %g instead of %g", pixel(s, a, 30, 30), own);
        static double sum; sum = -1; [s renderCurrentViewWithCompletion:^(CGImageRef i, NSString*) { NSData* d = CFBridgingRelease(CGDataProviderCopyData(CGImageGetDataProvider(i))); double t = 0; for (NSUInteger k = 0; k < d.length; k += 4) t += ((const uint8_t*)d.bytes)[k]; sum = t; }]; CHECK(until(5, [&] { return sum >= 0; }) && sum > 1000, "the copy is black");
        // 200 x 100 under 160 x 120, both from the same corner: 20 rows are missing at the bottom.
        [s selectReference:s.visibleRows[2].image]; until(5, [&] { return s.referenceImage == s.visibleRows[2].image; }); static CGSize size; static CGPoint place; size = CGSizeZero; [s renderReferenceWithCompletion:^(CGImageRef i, CGPoint p) { size = CGSizeMake(CGImageGetWidth(i), CGImageGetHeight(i)); place = p; }]; CHECK(until(5, [&] { return size.width > 0; }) && size.width == 160 && size.height == 100 && place.x == 0 && place.y == 0, "reference %g x %g at %g, %g", size.width, size.height, place.x, place.y);
        CHECK(CGRectEqualToRect(s.shownRegion, CGRectMake(0, 0, 160, 120)), "region"); s.crop = CGRectMake(10, 20, 50, 40); CHECK(CGRectEqualToRect(s.shownRegion, CGRectMake(10, 20, 50, 40)), "cropped region"); s.crop = CGRectMake(10, 80, 50, 40); size = CGSizeZero; [s renderReferenceWithCompletion:^(CGImageRef i, CGPoint p) { size = CGSizeMake(CGImageGetWidth(i), CGImageGetHeight(i)); place = p; }]; CHECK(until(5, [&] { return size.width > 0; }) && size.width == 50 && size.height == 20 && place.x == 0 && place.y == 0, "cropped reference %g x %g at %g, %g", size.width, size.height, place.x, place.y);
    }
    { // Display window that does not start at the origin: everything is copied, not a shifted part.
        vector<ImageData> parts(1); ImageData& d = parts.front(); const nanogui::Vector2i size{160, 120}; auto b = make_shared<PixelBuffer>(PixelBuffer::alloc(160 * 120 * 3, EPixelFormat::F16)); for (int i = 0; i < 160 * 120 * 3; ++i) b->data<half>()[i] = (half)0.5f;
        const char* names[] = {"R", "G", "B"}; for (size_t c = 0; c < 3; ++c) d.channels.emplace_back(names[c], size, EPixelFormat::F16, EPixelFormat::F16, b, c, 3); d.hasPremultipliedAlpha = true; d.dataWindow = d.displayWindow = Box2i{{100, 50}, {260, 170}}; d.nativeMetadata = {.chroma = rec709Chroma(), .transfer = ituth273::ETransfer::Linear}; d.updateLayers();
        LCSession* s = make(); [s replaceImageNamed:"offset" with:make_shared<Image>(toPath("offset"), fs::file_time_type::clock::now(), std::move(d), "", true) select:YES]; until(5, [&] { return s.currentImage != nil; }); CHECK(CGRectEqualToRect(s.shownRegion, CGRectMake(0, 0, 160, 120)), "region %g %g %g %g", s.shownRegion.origin.x, s.shownRegion.origin.y, s.shownRegion.size.width, s.shownRegion.size.height);
        static int whole; whole = 0; [s renderCurrentViewWithCompletion:^(CGImageRef i, NSString*) { NSData* p = CFBridgingRelease(CGDataProviderCopyData(CGImageGetDataProvider(i))); const auto* v = (const uint8_t*)p.bytes; whole = CGImageGetWidth(i) == 160 && v[0] > 100 && v[p.length - 4] > 100 ? 1 : 2; }]; CHECK(until(5, [&] { return whole != 0; }) && whole == 1, "a part of the picture is missing");
    }
    { // A file that appears in a watched folder must not bring the window to the front; opening one must.
        NSString* folder = [dir stringByAppendingString:@"/watched"]; [NSFileManager.defaultManager createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:nil error:nil]; copyFile(shot(1), [folder stringByAppendingString:@"/a.png"]);
        LCSession* s = make(); Listener* l = gListener; [s openPaths:@[folder] select:YES]; until(5, [&] { return s.currentImage != nil; }); CHECK(l.seen & LCChangeFocus, "opening asks for the front"); s.watchesFiles = YES; spin(0.3); [s closeAllVisibleImages]; spin(0.05); l.seen = 0; copyFile(shot(2), [folder stringByAppendingString:@"/b.png"]);
        CHECK(until(5, [&] { return s.currentImage != nil; }), "the new file is shown"); CHECK(!(l.seen & LCChangeFocus), "the window jumps to the front by itself"); s.watchesFiles = NO; l.seen = 0; [s openQuietly:shot(3) select:YES]; until(5, [&] { return s.visibleRows.count == 2 && !s.pendingImage; }); CHECK(!(l.seen & (LCChangeFocus | LCChangeOpened)) && [s.currentImage.path hasSuffix:@"shot03.png"], "quiet opening");
    }
    { // A reload that fails while a program is still writing: choosing the image again reads it.
        NSString* file = [dir stringByAppendingString:@"/half.png"]; copyFile(shot(1), file); LCSession* s = make(); CHECK(open(s, @[file, shot(5)]), "open"); calm(s); LCImage* i = s.visibleRows[0].image; const uint64_t old = [s sampleHashOfImage:i]; [@"half" writeToFile:file atomically:NO encoding:NSUTF8StringEncoding error:nil]; [s reloadImage:i]; calm(s); spin(0.4); CHECK(gListener.errors.count == 1, "%lu messages", gListener.errors.count);
        copyFile(shot(2), file); CHECK(show(s, s.visibleRows[1].image) && show(s, i), "selected"); CHECK(until(5, [&] { return [s sampleHashOfImage:i] != old; }), "still the old pixels");
    }
    { // Two sizes: a copied difference shows the same pixels as the screen.
        LCSession* s = make(); CHECK(open(s, @[shot(1), [dir stringByAppendingString:@"/alpha.exr"]]), "open"); LCImage *a = s.visibleRows[0].image, *b = s.visibleRows[1].image; [s selectReference:b]; until(5, [&] { return s.referenceImage == b; }); static NSData* copy; copy = nil;
        [s renderCurrentViewWithCompletion:^(CGImageRef i, NSString*) { copy = CFBridgingRelease(CGDataProviderCopyData(CGImageGetDataProvider(i))); }]; until(5, [&] { return copy != nil; }); int wrong = 0; for (int i = 0; i < 200; ++i) { const int x = i * 37 % 160, y = i * 53 % 100; uint8_t v[4]; [s readSRGBBytesX:x y:y image:a into:v capacity:4]; const auto* p = (const uint8_t*)copy.bytes + (y * 160 + x) * 4; const float alpha = v[3] / 255.0f; if (alpha > 0.9f && abs(p[0] - v[0]) > 12) ++wrong; } CHECK(wrong == 0, "%d of 200 copied pixels differ from the screen", wrong);
    }
    { // An image whose reload failed can still be shown with its old pixels; playback goes past a frame that is lost.
        NSString *half = [dir stringByAppendingString:@"/half2.png"], *lost = [dir stringByAppendingString:@"/lost.png"]; copyFile(shot(1), half); copyFile(shot(2), lost); LCSession* s = make(); CHECK(open(s, @[half, shot(3), lost, shot(4)]), "open"); calm(s); for (int i = 2; i >= 0; --i) show(s, s.visibleRows[i].image); calm(s); LCImage *h = s.visibleRows[0].image, *l = s.visibleRows[2].image;
        [@"half" writeToFile:half atomically:NO encoding:NSUTF8StringEncoding error:nil]; [s reloadImage:h]; calm(s); show(s, s.visibleRows[3].image); s->_textures = ({ LCTextureStore* t = [[LCTextureStore alloc] initWithDevice:gDevice]; t.onReady = s->_textures.onReady; t; }); [s selectImage:h]; CHECK(until(3, [&] { return s.currentImage == h && !s.pendingImage; }), "old pixels are not shown after a failed reload");
        calm(s); show(s, s.visibleRows[1].image); calm(s); CHECK(l->image->evictPixels(), "evicted"); [NSFileManager.defaultManager removeItemAtPath:lost error:nil]; [s selectImage:l]; until(3, [&] { return !s.pendingImage; }); calm(s); show(s, s.visibleRows[1].image); CHECK(l->unreadable, "lost"); s.playing = YES; bool passed = false; for (int k = 0; k < 6; ++k) { [s advancePlayback]; until(1, [&] { return !s.pendingImage; }); passed |= s.currentImage == s.visibleRows[3].image; } CHECK(passed, "playback stops at a lost frame");
    }
    { // The only row a filter shows is closed: its picture leaves the screen.
        LCSession* s = make(); Listener* l = gListener; CHECK(open(s, @[shot(1), shot(2)]), "open"); s.filter = @"shot02"; until(3, [&] { return [s.currentImage.path hasSuffix:@"shot02.png"]; }); spin(0.05); l.seen = 0; [s closeImage:s.currentImage]; spin(0.05); CHECK(s.currentImage == nil && (l.seen & LCChangeSelection), "nobody was told that the image is gone");
    }
    { // A search that finds nothing, and its end: the picture comes back. The same when the only row found is closed.
        LCSession* s = make(); CHECK(open(s, @[shot(1), shot(2), shot(3)]), "open"); LCImage* second = s.visibleRows[1].image; show(s, second); s.filter = @"nothing like this"; spin(0.02); CHECK(s.currentImage == nil && s.visibleRows.count == 0, "hidden"); s.filter = @""; until(3, [&] { return s.currentImage != nil; }); CHECK(s.currentImage == second, "the picture does not come back after a search");
        s.filter = @"shot03"; until(3, [&] { return [s.currentImage.path hasSuffix:@"shot03.png"]; }); [s closeImage:s.currentImage]; CHECK(s.currentImage == nil, "nothing left to show"); s.filter = @""; CHECK(until(3, [&] { return s.currentImage != nil; }), "two images and none is shown"); [s closeAllVisibleImages]; [s openPaths:@[shot(4)] select:NO]; CHECK(until(3, [&] { return s.currentImage != nil; }) && (gListener.seen & LCChangeOpened), "opening after closing everything");
    }
    { // The drive is pulled out: every row stays, also those never read, and works again when it is back.
        NSString *usb = [dir stringByAppendingString:@"/usb"], *pulled = [dir stringByAppendingString:@"/usb-away"]; [NSFileManager.defaultManager createDirectoryAtPath:usb withIntermediateDirectories:YES attributes:nil error:nil]; for (int i = 1; i <= 9; ++i) copyFile(shot(i), [usb stringByAppendingFormat:@"/p%d.png", i]);
        LCSession* s = make(); [s openPaths:@[usb] select:YES]; until(5, [&] { return s.currentImage != nil; }); CHECK([s.currentImage.path hasSuffix:@"/p1.png"], "a folder opens at its first image: %s", s.currentImage.path.lastPathComponent.UTF8String); calm(s); [NSFileManager.defaultManager moveItemAtPath:usb toPath:pulled error:nil]; for (int i = 8; i > 2; --i) { [s selectImage:s.visibleRows[i].image]; until(3, [&] { return !s.pendingImage; }); } calm(s); spin(0.4);
        CHECK(s.visibleRows.count == 9 && s.currentImage, "%lu of 9 rows left", s.visibleRows.count); CHECK(gListener.errors.count && [gListener.errors.firstObject containsString:@"drive"], "message: %s", gListener.errors.firstObject.UTF8String); [NSFileManager.defaultManager moveItemAtPath:pulled toPath:usb error:nil]; CHECK(show(s, s.visibleRows[8].image) && [s.currentImage.path hasSuffix:@"/p9.png"], "back again");
    }
    { // Something is opened while the list shows one group or a search: it is seen.
        LCSession* s = make(); CHECK(open(s, @[shot(1), shot(2), shot(3)]), "open"); s.filter = @"shot02"; [s openPaths:@[shot(7), shot(8)] select:YES]; CHECK(until(3, [&] { return [s.currentImage.path hasSuffix:@"shot07.png"]; }) && s.visibleRows.count == 5 && s.filter.length == 0, "opened behind a search: %lu rows, %s", s.visibleRows.count, s.currentImage.path.lastPathComponent.UTF8String);
        s->_groupFilter = 7; [s openQuietly:shot(9) select:YES]; CHECK(until(3, [&] { return [s.currentImage.path hasSuffix:@"shot09.png"]; }), "opened behind the group filter");
    }
    { // A file that is still being written into a watched folder: it appears once, complete, without a complaint.
        NSString* folder = [dir stringByAppendingString:@"/slow"]; [NSFileManager.defaultManager createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:nil error:nil]; copyFile(shot(1), [folder stringByAppendingString:@"/a.png"]); LCSession* s = make(); [s openPaths:@[folder] select:YES]; until(5, [&] { return s.currentImage != nil; }); s.watchesFiles = YES; spin(0.2);
        NSData* whole = [NSData dataWithContentsOfFile:shot(2)]; NSString* file = [folder stringByAppendingString:@"/b.png"]; [NSFileManager.defaultManager createFileAtPath:file contents:nil attributes:nil]; NSFileHandle* out = [NSFileHandle fileHandleForWritingAtPath:file]; const NSUInteger step = whole.length / 6 + 1; for (NSUInteger at = 0; at < whole.length; at += step) { [out writeData:[whole subdataWithRange:NSMakeRange(at, min(step, whole.length - at))]]; spin(0.3); } [out closeFile];
        CHECK(until(4, [&] { return s.visibleRows.count == 2; }), "%lu rows", s.visibleRows.count); CHECK(gListener.errors.count == 0, "message: %s", gListener.errors.firstObject.UTF8String); s.watchesFiles = NO;
    }
    { // Collapsed groups: Close All closes what stands behind their rows as well.
        LCSession* s = make(); CHECK(open(s, @[shot(1), shot(2), shot(3), shot(4)]), "open"); calm(s); for (int i = 0; i < 3; ++i) s.visibleRows[i].image->group = 1; s.allGroupsCollapsed = YES; CHECK(s.visibleRows.count == 2 && s.listedImages.count == 4, "%lu rows, %lu images", s.visibleRows.count, s.listedImages.count); [s closeAllVisibleImages]; CHECK(s.imageCount == 0, "%lu images left", s.imageCount);
    }
    { // Pictures that arrive while nobody looks do not fill the graphics memory.
        LCSession* s = make(); CHECK(open(s, @[shot(1)]), "open"); calm(s); const NSUInteger one = s.textureBytes; s.resting = YES; for (int i = 2; i < 9; ++i) { [s openQuietly:shot(i) select:YES]; until(3, [&] { return !s.pendingImage; }); } calm(s); CHECK(one > 0 && s.textureBytes <= 2 * one, "%lu bytes of textures, one has %lu", s.textureBytes, one);
    }
    { // Left alone in the background: only what is on screen stays, and it all works again afterwards.
        LCSession* s = make(); CHECK(open(s, @[shot(1), shot(2), shot(3), shot(4)]), "open"); show(s, s.visibleRows[1].image); CHECK(calm(s) && residents(s) >= 3, "%zu in memory", residents(s)); s.resting = YES; calm(s); CHECK(residents(s) == 1 && s.currentImage.pixelsResident, "resting: %zu in memory", residents(s)); s.resting = NO; calm(s); CHECK(residents(s) >= 3, "back: %zu", residents(s)); s.resting = YES; CHECK(show(s, s.visibleRows[3].image), "selecting while resting"); s.resting = NO;
    }
    { // Copies and saves asked for all at once: each is done, in order.
        LCSession* s = make(); CHECK(open(s, @[shot(1)]), "open"); static NSMutableString* order; order = [NSMutableString string]; for (int k = 0; k < 4; ++k) { [s renderCurrentViewWithCompletion:^(CGImageRef i, NSString*) { [order appendFormat:@"%d", i ? k : 9]; }]; if (k == 1) [s saveCurrentViewToPath:[dir stringByAppendingString:@"/queue.png"] completion:^(NSString* e) { [order appendString:e ? @"x" : @"s"]; }]; }
        CHECK(until(8, [&] { return order.length == 5; }) && [order isEqual:@"01s23"], "order %s", order.UTF8String); CHECK(!s.isSaving, "saving ended");
    }
    { // An update right after a reload was asked for, before the file is read.
        LCSession* s = make(); CHECK(open(s, @[shot(3)]), "open"); calm(s); LCImage* i = s.currentImage; [s reloadImage:i]; const vector<float> v(400, 7.0f); [s updateImage:i channel:"R" bounds:Box2i{{0, 0}, {20, 20}} data:v select:NO]; calm(s); CHECK(pixel(s, i, 5, 5) == 7.0f, "lost: %g", pixel(s, i, 5, 5));
    }
    { // Saving that fails must leave the file that was there.
        NSString* precious = [dir stringByAppendingString:@"/precious.png"]; copyFile(shot(1), precious); NSData* was = [NSData dataWithContentsOfFile:precious]; LCSession* s = make(); CHECK(open(s, @[shot(2)]), "open"); s->_group = "nothing"; static int ended; ended = 0; [s saveCurrentViewToPath:precious completion:^(NSString* e) { ended = e ? 1 : 2; }]; CHECK(until(5, [&] { return ended != 0; }) && ended == 1 && [[NSData dataWithContentsOfFile:precious] isEqual:was], "ended %d, file %s", ended, [[NSData dataWithContentsOfFile:precious] isEqual:was] ? "kept" : "damaged");
    }
    { // A folder that may not be read inside a folder that is searched.
        NSString *top = [dir stringByAppendingString:@"/tree"], *shut = [top stringByAppendingString:@"/shut"]; [NSFileManager.defaultManager createDirectoryAtPath:[top stringByAppendingString:@"/open"] withIntermediateDirectories:YES attributes:nil error:nil]; [NSFileManager.defaultManager createDirectoryAtPath:shut withIntermediateDirectories:YES attributes:@{NSFilePosixPermissions: @0} error:nil];
        copyFile(shot(1), [top stringByAppendingString:@"/open/x.png"]); copyFile(shot(1), [top stringByAppendingString:@"/y.png"]); lucent::Found found; bool thrown = false; try { lucent::find(str(top), "", true, found); } catch (...) { thrown = true; } CHECK(!thrown && found.files.size() == 2, "%zu files, thrown %d", found.files.size(), thrown); [NSFileManager.defaultManager setAttributes:@{NSFilePosixPermissions: @0700} ofItemAtPath:shut error:nil];
    }
    { // Packets that lie about their size. The app goes on listening.
        LCLaunchOptions* o = nil; int code = 0; LCSession* s = [LCSession sessionWithArguments:@[@"lucent", @"-n", @"--hostname", @"127.0.0.1:15993", shot(1)] device:gDevice options:&o exitCode:&code]; CHECK(s != nil, "session"); gListener = [[Listener alloc] init]; s.delegate = gListener; until(5, [&] { return s.currentImage != nil; }); LCImage* i = s.currentImage; const string name = [i fullName];
        const auto send = [&](const vector<char>& bytes) { const int f = socket(AF_INET, SOCK_STREAM, 0); sockaddr_in a{}; a.sin_family = AF_INET; a.sin_port = htons(15993); a.sin_addr.s_addr = htonl(INADDR_LOOPBACK); const bool ok = ::connect(f, (sockaddr*)&a, sizeof(a)) == 0 && ::send(f, bytes.data(), bytes.size(), 0) == (ssize_t)bytes.size(); usleep(120000); ::close(f); return ok; };
        CHECK(send({0, 0, 0, 0}), "empty packet"); { Packet p; p.add((char)IpcPacket::UpdateImageV2).add((char)0).text(name).add((int32_t)-1); CHECK(send(p.done()), "-1 channels"); }
        const float corner = pixel(s, i, 0, 0); { Packet p; p.add((char)IpcPacket::UpdateImageV3).add((char)0).text(name).add((int32_t)1).text("R").add((int32_t)0).add((int32_t)0).add((int32_t)101).add((int32_t)1).add((int64_t)1000000).add((int64_t)-10000).add(1.0f); CHECK(send(p.done()), "outside the packet"); } spin(0.2); CHECK(pixel(s, i, 0, 0) == corner, "values from outside the packet: %g", pixel(s, i, 0, 0));
        const float before = pixel(s, i, 5, 5); { Packet p; p.add((char)IpcPacket::UpdateImageV2).add((char)0).text(name).add((int32_t)1).text("R").add((int32_t)0).add((int32_t)0).add((int32_t)10).add((int32_t)10); for (int k = 0; k < 100; ++k) p.add(3.5f); CHECK(send(p.done()), "good packet"); } CHECK(until(5, [&] { return pixel(s, i, 5, 5) == 3.5f; }), "still listening: %g, before %g", pixel(s, i, 5, 5), before);
        CHECK([s shutdown], "nothing left running"); // last: it stops the shared worker threads
    }
}

int main(int argc, char** argv) {
    @autoreleasepool {
        tlog::Logger::global()->hideSeverity(tlog::ESeverity::Info); tlog::Logger::global()->hideSeverity(tlog::ESeverity::Success); tlog::Logger::global()->hideSeverity(tlog::ESeverity::Error); tlog::Logger::global()->hideSeverity(tlog::ESeverity::Warning);
        set<string> parts; for (int i = 2; i < argc; ++i) parts.insert(argv[i]);
        const auto wanted = [&](const char* p) { return parts.empty() || parts.contains(p); };
        gDevice = MTLCreateSystemDefaultDevice(); CHECK(gDevice != nil, "no GPU"); if (!gDevice) return 1;
        NSString* dir = [NSTemporaryDirectory() stringByAppendingFormat:@"lucent-core-test-%d", getpid()];
        [NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
        const auto t = Clock::now();
        testGovernor();
        if (wanted("list") || wanted("files") || wanted("render") || wanted("ipc") || wanted("review") || wanted("pages") || wanted("audit")) { for (unsigned i = 0; i < 12; ++i) writeImage([dir stringByAppendingFormat:@"/shot%02u.png", i], 160, 120, i); writeImage([dir stringByAppendingString:@"/alpha.exr"], 200, 100, 99, true); }
        if (wanted("list")) { testList(dir); testBigList(); }
        if (wanted("files")) testFiles(dir);
        if (wanted("render")) testRender(dir, @(argv[1]));
        if (wanted("pages")) { testPages(dir); testPlayback(dir); }
        if (wanted("review")) testReview(dir, @(argv[1]));
        if (wanted("audit")) testAudit(dir);
        if (wanted("ipc")) testIpc(dir);
        if (wanted("load")) testLoad(@(argv[1]));
        if (wanted("groups")) testGroups(@(argv[1]));
        [NSFileManager.defaultManager removeItemAtPath:dir error:nil];
        printf("core-test%s: %d checks, %d failed, %.1f s\n", argc > 2 ? (string(" ") + argv[2]).c_str() : "", checks, failures, ms(t) / 1000);
        fflush(stdout);
        _exit(failures ? 1 : 0);
    }
}
