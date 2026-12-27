// Life of a session: start, change notifications, settings, shutdown.
#import "SessionInternal.h"
#include <tev/Common.h>
#include <tev/PixelBudget.h>
#include <tev/ThreadPool.h>
#include <ImfThreading.h>
#include <sys/sysctl.h>
#include <xsimd/xsimd.hpp>

using namespace tev;
using namespace std;

NSArray<NSString*>* transferNameList();
NSArray<NSString*>* primariesNameList();

#pragma clang diagnostic ignored "-Wincomplete-implementation" // the rest is in the categories
@implementation LCSession
// Implemented in the categories: List.mm, Loading.mm, View.mm.
@dynamic pendingLoads, activityText, systemLoad, visibleRows, filter, filterIsRegex, currentImage, referenceImage, pendingImage, currentChannelGroup, visibleChannelGroups,
    allGroupsCollapsed, groupFilterEnabled, exposure, offset, gamma, brightnessLimit, brightnessRolloff, clipToLdr, tonemap, metric, channelMask, minFilter, magFilter,
    whiteLevelSetting, customWhiteLevel, colorMultiplier, hasCrop, crop, inspectionTransfer, inspectionPrimaries, inspectionAdaptsWhitePoint, inspectionPremultipliedAlpha,
    falseColorMap, statistics, residentPixelBytes, pixelBudgetBytes, textureBytes;

- (instancetype)initForTestingWithDevice:(id<MTLDevice>)device {
    if ((self = [super init])) {
        _device = device;
        _rows = @[];
        _forward = true;
        _groupChannels = true;
        _fps = 24;
        uint64_t memory = 16ull << 30;
        size_t length = sizeof(memory);
        sysctlbyname("hw.memsize", &memory, &length, nullptr, 0);
        // Only looked-at images and neighbours are decoded, so a small budget is enough and leaves the memory to other apps.
        const char* custom = getenv("LUCENT_PIXEL_BUDGET_MB");
        _budget = defaultPixelBudgetBytes(memory, custom);
        if (!custom) _budget = min<size_t>(_budget, 2ull << 30);
        Imf::setGlobalThreadCount(lucent::workerThreads());

        _textures = [[LCTextureStore alloc] initWithDevice:device];
        __weak LCSession* weak = self;
        _textures.onReady = ^(LCImage* image) {
            LCSession* s = weak;
            LCImage* waitedFor = s ? (s->_pending ?: s->_current) : nil;
            if (s && image == waitedFor && image->image && canHaveTexture(*image->image) && [s->_textures failedFor:image channels:[s channelsOf:image group:[s groupFor:image]]]) {
                [s report:fmt::format("{} cannot be shown: the graphics memory is full. Close some images or other apps, then select it again.", image->title)];
            }
            [s settle];
            if (s && (image == s->_current || image == s->_reference)) [s changed:LCChangeTexture];
        };
        lucent::startGovernor([weak] {
            LCSession* s = weak;
            if (!s) return;
            [s enforceBudget]; // under memory pressure this frees everything that is not on screen
            [s setNeedsPump];
        });
    }
    return self;
}

- (BOOL)shutdown {
    if (_stopped.exchange(true)) return YES;
    if (_watchTimer) { dispatch_source_cancel(_watchTimer); _watchTimer = nil; }
    setShuttingDown();
    if (_ipcThread.joinable()) _ipcThread.join();
    // Decodes nobody will see get a moment to end. A disk that does not answer must not keep the app from quitting, and a pool may only be
    // closed when it is empty.
    const array pools{&ThreadPool::blockingIo(), &ThreadPool::global()};
    for (auto* pool : pools) pool->waitUntilFinishedFor(chrono::seconds(1));
    for (auto* pool : pools) if (pool->numTasksInSystem() > 0) return NO;
    for (auto* pool : pools) pool->shutdown();
    return YES;
}

- (void)changed:(LCChange)changes {
    _changes |= changes;
    if (_changesScheduled) return;
    _changesScheduled = true;
    __weak LCSession* weak = self;
    onMain([weak] {
        LCSession* s = weak;
        if (!s) return;
        s->_changesScheduled = false;
        const LCChange now = exchange(s->_changes, (LCChange)0);
        [s.delegate session:s didChange:now];
    });
}

- (void)report:(string)message {
    tlog::error("{}", message);
    _errors.push_back(std::move(message));
    if (_errorsScheduled) return;
    _errorsScheduled = true;
    __weak LCSession* weak = self;
    // A moment later, so that several failures of one action become one message.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 300 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        LCSession* s = weak;
        if (!s) return;
        s->_errorsScheduled = false;
        const auto errors = exchange(s->_errors, {});
        if (errors.empty()) return;
        string text = errors.front();
        if (errors.size() > 1) text = fmt::format("{} problems:\n- {}", errors.size(), join(errors, "\n- "));
        [s.delegate session:s didFail:ns(text)];
    });
}

- (NSUInteger)imageCount { return _images.size(); }

// ---- settings ----

- (BOOL)playing { return _playing; }
- (void)setPlaying:(BOOL)v { if (_playing != v) { _playing = v; [self changed:LCChangeSettings]; } }
- (float)framesPerSecond { return _fps; }
- (void)setFramesPerSecond:(float)v { _fps = clamp(v, 0.00001f, 100000.0f); [self changed:LCChangeSettings]; }
- (BOOL)watchesFiles { return _watches; }
- (void)setWatchesFiles:(BOOL)v { _watches = v; [self updateWatching]; [self changed:LCChangeSettings]; }
- (BOOL)autoFit { return _autoFit; }
- (void)setAutoFit:(BOOL)v { _autoFit = v; [self changed:LCChangeSettings]; }
- (BOOL)resizesWindowOnLoad { return _resizes; }
- (void)setResizesWindowOnLoad:(BOOL)v { _resizes = v; [self changed:LCChangeSettings]; }

+ (NSArray<NSString*>*)transferNames { return transferNameList(); }
+ (NSArray<NSString*>*)primariesNames { return primariesNameList(); }
- (NSString*)versionText { return [NSString stringWithFormat:@"2.0.0, based on tev " TEV_VERSION " (%s)", xsimd::default_arch::name()]; }

- (NSArray<NSArray<NSString*>*>*)networkStatus {
    if (!_ipc) return @[@[@"Status", @"IPC is not available."]];
    NSString* state = _ipc->isPrimaryInstance() ? @"Listening to %@" : _ipc->isConnectedToPrimaryInstance() ? @"Connected to %@" : @"Failed to connect to %@";
    NSMutableArray* rows = [NSMutableArray arrayWithObject:@[@"Status", [NSString stringWithFormat:state, ns(_ipc->hostname())]]];
    if (_ipc->isPrimaryInstance()) [rows addObject:@[@"Active connections", @(_ipc->nActiveConnections()).stringValue]];
    [rows addObject:@[@"Bytes sent", @(_ipc->nTotalBytesSent()).stringValue]];
    [rows addObject:@[@"Bytes received", @(_ipc->nTotalBytesReceived()).stringValue]];
    return rows;
}
@end
