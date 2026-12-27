// Lucent native: state shared by the LCSession categories. Main thread only unless noted. GPLv3.
#pragma once
#import "LucentCore.h"
#include "Governor.h"
#include "Statistics.h"

#include <tev/Image.h>
#include <tev/Ipc.h>
#include <tev/SimilarityGroups.h>
#include <tev/imageio/ImageLoader.h>

#include <deque>
#include <map>
#include <memory>
#include <optional>
#include <set>
#include <string>
#include <thread>
#include <unordered_map>
#include <unordered_set>
#include <vector>

inline NSString* ns(std::string_view s) { return [[NSString alloc] initWithBytes:s.data() length:s.size() encoding:NSUTF8StringEncoding] ?: @""; }
inline std::string str(NSString* s) { return s ? std::string{s.UTF8String} : std::string{}; }
void onMain(std::function<void()> f); // runs f on the main thread later; dropped after shutdown

@interface LCAttribute ()
- (instancetype)initWithNode:(const tev::AttributeNode&)node;
@end

@interface LCImage () {
@public
    std::string filePath, selector, title; // title = caption
    bool renamed;
    std::shared_ptr<tev::Image> image;      // null while the row is a placeholder
    tev::ImageSignature signature;
    bool hasSignature;
    size_t group;
    bool visible, closed, needsReload;
    bool behind;                            // matches the search, but only the row of its collapsed group is shown
    bool extraPart;                         // row for a further part of a file; the first part keeps the row the file was opened with
    bool unreadable;                        // the last read failed: not tried again until the user asks for it
    uint64_t generation;                    // counts replaced contents; a decode that started before is thrown away
    std::vector<std::function<void()>> pendingUpdates; // network updates that arrived before the pixels
    size_t pendingUpdateBytes;
    size_t decodedBytes;                    // size of the pixels when they were last in memory
    NSUInteger version;
    uint64_t lastShown;
}
- (instancetype)initWithPath:(std::string)path selector:(std::string)selector;
- (std::string)fullName; // same as tev::Image::name(), also for a placeholder
@end

@interface LCRow ()
- (instancetype)initWithImage:(LCImage*)image number:(NSUInteger)number unique:(NSRange)unique hidden:(NSUInteger)hidden head:(BOOL)head collapsed:(BOOL)collapsed;
@end

@interface LCTexture ()
- (instancetype)initWithTexture:(id<MTLTexture>)texture layout:(LCChannelLayout)layout size:(CGSize)size;
@end

@interface LCStatistics ()
- (instancetype)initWithStatistics:(const lucent::Statistics&)statistics;
@end

@interface LCLaunchOptions () {
@public
    BOOL _maximize, _hideUi, _lowDynamicRange, _resizeWindowToFit, _play, _hasWindowSize;
    CGSize _windowSize;
}
@end

// GPU textures, prepared on a worker with its own command queue.
@interface LCTextureStore : NSObject
- (instancetype)initWithDevice:(id<MTLDevice>)device;
@property(copy) void (^onReady)(LCImage* image); // main thread
- (nullable LCTexture*)readyTextureFor:(LCImage*)image channels:(const std::vector<std::string>&)channels;
- (void)prepare:(LCImage*)image channels:(const std::vector<std::string>&)channels urgent:(BOOL)urgent; // no-op when ready or on its way
- (BOOL)failedFor:(LCImage*)image channels:(const std::vector<std::string>&)channels; // the GPU refused it; not tried again while the image stays selected
- (void)contentChanged:(LCImage*)image; // keeps the old texture until the new one is ready
- (void)keepOnly:(const std::unordered_set<const void*>&)images;
- (void)remove:(LCImage*)image;
@property(readonly) NSUInteger bytes;
@end
bool canHaveTexture(const tev::Image& image); // false above the GPU's size limit

struct ViewState {
    float exposure = 0, offset = 0, gamma = 2.2f, brightnessLimit = 8, brightnessRolloff = 2;
    bool clipToLdr = false;
    tev::ETonemap tonemap = tev::ETonemap::Gamma;
    tev::EMetric metric = tev::EMetric::AbsoluteError;
    LCChannelMask mask = LCChannelMaskAll;
    LCInterpolation minFilter = LCInterpolationTrilinear, magFilter = LCInterpolationNearest;
    LCWhiteLevelSetting whiteLevelSetting = LCWhiteLevelSystem;
    float customWhiteLevel = 80;
    float background[4] = {0, 0, 0, 0}; // straight alpha
    std::optional<tev::Box2i> crop;     // display window coordinates
    tev::chroma_t chroma = tev::rec709Chroma();
    size_t transfer = 0; // index into the TRANSFERS table
    bool adaptWhite = false, premultiplied = true;
};

struct FolderWatch { std::set<std::string> selectors; std::set<std::string> seen; };
enum class Purpose { Waiting, Neighbour, Preview };

namespace lucent {
struct Found { // files behind a list of paths
    std::vector<std::pair<std::string, std::string>> files; // path, channel selector
    std::map<std::string, FolderWatch> folders;
    std::vector<std::string> problems;
};
void eachFile(bool recursive, const std::filesystem::path& folder, const std::function<bool(const std::filesystem::directory_entry&)>& f); // f returns false to stop // folders that vanish or may not be read are passed over
void find(const std::string& path, const std::string& selector, bool recursive, Found& found); // any thread; reads folders
}

@interface LCSession () {
@public
    id<MTLDevice> _device;
    std::vector<LCImage*> _images;
    NSArray<LCRow*>* _rows;
    LCImage *_current, *_reference, *_pending, *_pendingReference, *_previous;
    LCImage* _hiddenByFilter;                 // what was on screen when the last visible row went away
    bool _unselected;                         // nothing is selected although there are images: the next row that appears is
    bool _keepPlaying;                        // the pending selection came from playback
    std::string _group, _wantedGroup;         // channel group on screen, and the one being prepared (empty = none)
    std::string _filter;
    bool _regex;
    size_t _groupFilter;
    std::unordered_set<size_t> _collapsed;
    ViewState _view;

    LCTextureStore* _textures;
    tev::ImageLoaderSettings _loaderSettings;
    bool _groupChannels, _recursive;
    std::map<const void*, std::pair<LCImage*, Purpose>> _running;
    std::vector<LCImage*> _requested;         // decodes somebody asked for by name (reload, IPC)
    std::unordered_set<const void*> _failedPreviews;
    bool _forward;                            // direction of the last step, for the neighbour order
    bool _pumpScheduled, _retryScheduled;
    bool _sweeping; size_t _sweepTotal;
    std::vector<std::string> _errors; bool _errorsScheduled;
    size_t _budget;
    uint64_t _tick;
    std::map<std::string, FolderWatch> _folders;
    dispatch_source_t _watchTimer; dispatch_queue_t _watchQueue; bool _watchBusy, _foldersStale;
    std::shared_ptr<std::map<std::string, std::pair<uintmax_t, std::filesystem::file_time_type>>> _unsettled; // files that changed since the last look

    LCStatistics* _statistics; std::string _statisticsKey, _statisticsRunning; bool _statisticsScheduled;
    std::set<LCImage*> _toBump;               // images whose statistics are out of date
    bool _rowsDirty;                          // rows were added; the list is rebuilt once for all of them

    LCChange _changes; bool _changesScheduled;
    BOOL _playing, _watches, _autoFit, _resizes; float _fps;
    bool _separate;                           // comparesSeparately
    size_t _queuedBytes;                      // network updates that wait for pixels, all images
    int _saving;
    bool _resting;
    int _finding;                             // folders are being searched for images
    std::deque<dispatch_block_t> _exports; bool _exporting; // copies and saves run one after the other: each needs up to 20 bytes per pixel for a moment
    id<MTLTexture> _colorMap;

    std::shared_ptr<tev::Ipc> _ipc; std::thread _ipcThread;
    std::atomic<bool> _stopped;
}
- (void)changed:(LCChange)changes;
- (void)report:(std::string)message; // collected, then shown as one message
@end

@interface LCSession (List)
- (void)rowsAdded; // like rowsChanged, but once per run loop turn however many files arrive
- (void)rowsChanged; // recomputes visibility and rows; may move the selection off a hidden image
- (LCImage*)imageNamed:(std::string_view)name;
- (LCImage*)comparedReference; // the reference the current image is compared with, nil when there is no comparison on screen
- (void)dropUpdates:(LCImage*)image;
- (void)exportNext:(dispatch_block_t)start; // start has to call exportDone when it has finished, on the main thread
- (void)exportDone;
- (BOOL)isBeingRead:(LCImage*)image; // new pixels are on their way: an update has to go into them too
- (LCImage*)anchor;  // what the user sees as selected: the pending image if there is one
- (std::vector<std::string>)channelsOf:(LCImage*)image group:(std::string_view)group; // names the shader needs, taken from the selected image for a reference
- (std::string)groupFor:(LCImage*)image; // current group if the image has it, else its first group
- (void)settle;      // shows the pending image, reference or channel group when everything it needs is ready
- (void)insertImage:(LCImage*)image at:(size_t)index;
- (void)dropImage:(LCImage*)image;
- (void)choose:(LCImage*)image keepPlaying:(BOOL)keepPlaying;
- (LCImage*)neighbourOf:(LCImage*)image forward:(BOOL)forward;
- (void)applyGroups;
@end

@interface LCSession (Loading)
- (void)setNeedsPump;
- (void)needPixels:(LCImage*)image;
- (void)enforceBudget;
- (void)addFound:(lucent::Found)found select:(BOOL)select last:(BOOL)last;
- (void)finishAdding:(std::vector<LCImage*>)added select:(BOOL)select last:(BOOL)last;
- (void)finishAdding:(std::vector<LCImage*>)added select:(BOOL)select last:(BOOL)last quietly:(BOOL)quietly;
- (void)replaceImageNamed:(std::string)name with:(std::shared_ptr<tev::Image>)image select:(BOOL)select;
- (void)startSweep;
- (void)updateWatching;
- (void)adopt:(std::shared_ptr<tev::Image>)fresh into:(LCImage*)image;
- (void)pump;
@end

@interface LCSession (View)
- (void)updateImage:(LCImage*)image channel:(std::string_view)channel bounds:(tev::Box2i)bounds data:(std::span<const float>)data select:(BOOL)select;
@end
