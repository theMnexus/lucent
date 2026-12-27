// Lucent native: the only interface between the C++ core and the Swift app. GPLv3, see LICENSE.txt.
// Rules: every method is main-thread only unless it says otherwise. Nothing here blocks on a decode, a disk read or the GPU.
// All list, selection, grouping, filter, budget and statistics logic lives behind this header. Swift shows state and sends commands.
#pragma once
#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, LCTonemap) { LCTonemapGamma = 0, LCTonemapFalseColor, LCTonemapPositiveNegative, LCTonemapCount };
typedef NS_ENUM(NSInteger, LCMetric) { LCMetricError = 0, LCMetricAbsolute, LCMetricSquared, LCMetricRelativeAbsolute, LCMetricRelativeSquared, LCMetricCount };
typedef NS_ENUM(NSInteger, LCInterpolation) { LCInterpolationNearest = 0, LCInterpolationBilinear, LCInterpolationTrilinear };
typedef NS_ENUM(NSInteger, LCWhiteLevelSetting) { LCWhiteLevelSystem = 0, LCWhiteLevelCustom, LCWhiteLevelImage };
typedef NS_ENUM(NSInteger, LCChannelLayout) { LCChannelLayoutR = 0, LCChannelLayoutRG, LCChannelLayoutRGB, LCChannelLayoutRA, LCChannelLayoutRGA, LCChannelLayoutRGBA };
typedef NS_OPTIONS(NSUInteger, LCChannelMask) { LCChannelMaskRed = 1, LCChannelMaskGreen = 2, LCChannelMaskBlue = 4, LCChannelMaskAlpha = 8, LCChannelMaskAll = 15 };
typedef NS_OPTIONS(NSUInteger, LCChange) {
    LCChangeRows = 1 << 0,       // visibleRows changed (images, order, filter, groups, captions)
    LCChangeSelection = 1 << 1,  // current, reference, pending selection or channel group changed
    LCChangeTexture = 1 << 2,    // a texture became ready or its content changed: redraw the canvas
    LCChangeStatistics = 1 << 3, // statistics for the current view are ready or gone
    LCChangeView = 1 << 4,       // a view parameter changed (exposure, tonemap, crop, ...)
    LCChangeSettings = 1 << 5,   // playback, watch, auto fit, resize on load, regex, UI visibility request
    LCChangeProgress = 1 << 6,   // number of pending loads changed
    LCChangeFocus = 1 << 7,      // something asked for the window to come to the front (IPC grabFocus, opened files)
    LCChangeOpened = 1 << 9,     // files were opened by the user or a client, and one of them is being selected
    LCChangeGraphics = 1 << 8,   // vector graphics of a shown image changed
};

@interface LCAttribute : NSObject
@property(readonly) NSString* name;
@property(readonly) NSString* value;
@property(readonly) NSString* type;
@property(readonly) NSArray<LCAttribute*>* children;
@end

// One open image. The object stays the same for the life of its row, also across unload, read-back and the first decode.
@interface LCImage : NSObject
@property(readonly) NSString* name;      // full name, may contain a part and channel selector
@property(readonly) NSString* caption;   // what the list shows; the user can rename it
@property(readonly) NSString* path;
@property(readonly) NSString* details;   // multi-line tooltip, same text as Image::toString()
@property(readonly) BOOL loaded;         // NO while the row is a placeholder for a file that has not been decoded yet
@property(readonly) BOOL pixelsResident;
@property(readonly) BOOL closed;         // its row is gone
@property(readonly) CGSize size;         // data window size in pixels
@property(readonly) CGRect dataWindow;
@property(readonly) CGRect displayWindow;
@property(readonly) float whiteLevel;
@property(readonly) NSUInteger version;  // goes up when the content is replaced (reload, network)
@property(readonly) NSUInteger similarityGroup; // 0 = none
@property(readonly) NSArray<NSString*>* channelGroups;
@property(readonly) NSArray<LCAttribute*>* attributes;
- (NSArray<NSString*>*)channelsInGroup:(NSString*)group;
@end

@interface LCRow : NSObject
@property(readonly) LCImage* image;
@property(readonly) NSUInteger number;      // 1-based position among visible rows
@property(readonly) NSRange uniquePart;     // UTF-16 range of `caption` left after removing the common start and end of all visible names
@property(readonly) NSUInteger hiddenCount; // members hidden behind a collapsed group, shown as "+N"
@property(readonly) BOOL groupHead;
@property(readonly) BOOL groupCollapsed;
@end

// A GPU texture that is completely uploaded, mipmaps included. Safe to draw at once.
@interface LCTexture : NSObject
@property(readonly) id<MTLTexture> texture;
@property(readonly) LCChannelLayout layout;
@property(readonly) CGSize size;
@end

@interface LCStatistics : NSObject
@property(readonly) float minimum, mean, maximum;
@property(readonly) NSInteger channelCount;
@property(readonly) NSInteger binCount;       // bins per channel
@property(readonly) NSInteger zeroBin;
@property(readonly) NSData* histogram;        // float32, channelCount * binCount, normalized as in ImageCanvas::computeCanvasStatistics
@property(readonly) NSData* colors;           // float32 RGB per channel
@end

// Tells the app how to draw one vector graphics command (IPC VectorGraphics), same meaning as tev::VgCommand.
typedef struct { int32_t type; int32_t count; float data[8]; } LCGraphicsCommand;

@class LCSession;
@protocol LCSessionDelegate <NSObject>
- (void)session:(LCSession*)session didChange:(LCChange)changes; // main thread, coalesced to one call per run loop turn
- (void)session:(LCSession*)session didFail:(NSString*)message;  // show to the user
@end

@interface LCLaunchOptions : NSObject
@property(readonly) BOOL maximize, hideUi, lowDynamicRange, resizeWindowToFit, play;
@property(readonly) CGSize windowSize;       // default 1024 x 800
@property(readonly) BOOL hasWindowSize;
@end

@interface LCSession : NSObject
// Parses the command line exactly like the old main.cpp (same flags, same messages). Returns nil and sets *exitCode when the process must
// end without a window: --help, --version, --convert-to, a parse error, or when the files were sent to an instance that is already running.
+ (nullable instancetype)sessionWithArguments:(NSArray<NSString*>*)arguments device:(id<MTLDevice>)device options:(LCLaunchOptions* _Nullable* _Nonnull)options exitCode:(int*)exitCode;
// For tests: no IPC, no stdin, default settings.
- (instancetype)initForTestingWithDevice:(id<MTLDevice>)device;
- (instancetype)init NS_UNAVAILABLE;
@property(weak, nullable) id<LCSessionDelegate> delegate;
- (BOOL)shutdown; // stops IPC and workers; call once before exit. NO: something is still running, end the process without waiting for it
@property(readonly) BOOL isSaving; // a file is being written: do not quit yet

// Opening. A row appears in the list at once. Only the selected image and its neighbours are decoded; the other files wait until they are
// selected, so opening a thousand files costs no more than opening five. Folders skip files that are not images.
- (void)openPaths:(NSArray<NSString*>*)paths select:(BOOL)select; // the first of them is shown, and with NO only when nothing else is
- (void)openPath:(NSString*)path channelSelector:(NSString*)selector select:(BOOL)select;
@property(nonatomic) BOOL opensSubfolders; // a folder brings the images of the folders inside it as well; hidden folders and packages are passed over
- (LCImage*)openQuietly:(NSString*)path select:(BOOL)select; // a picture that arrives by itself: the window stays where it is
@property(readonly) NSUInteger pendingLoads; // decodes running or waited for, plus files left in a grouping pass
@property(readonly, nullable) NSString* activityText; // "Grouping: 120 of 300 files", nil when idle
@property(readonly) NSInteger systemLoad; // 0 free, 1 busy, 2 tight: how much the app holds back for the rest of the Mac
@property(readonly) NSUInteger imageCount;

// List
@property(readonly) NSArray<LCRow*>* visibleRows;
- (NSInteger)rowIndexOfImage:(nullable LCImage*)image; // NSNotFound when hidden
- (void)moveImage:(LCImage*)image toRow:(NSInteger)row;
- (void)renameImage:(LCImage*)image caption:(NSString*)caption;
- (void)closeImage:(LCImage*)image;
- (void)closeAllVisibleImages; // all listedImages
@property(readonly) NSArray<LCImage*>* listedImages; // the rows, and the members behind the row of a collapsed group
- (void)reloadImage:(LCImage*)image;
- (void)reloadAllImages;
@property(copy, nonatomic) NSString* filter;     // "image:group"
@property(nonatomic) BOOL filterIsRegex;

// Selection
@property(readonly, nullable) LCImage* currentImage;     // on screen now
@property(readonly, nullable) LCImage* referenceImage;
@property(readonly, nullable) LCImage* previousImage;     // on screen before the current one
@property(readonly, nullable) LCImage* pendingReference;  // chosen for comparing, still being read
@property(readonly, nullable) LCImage* pendingImage;      // selected, still being read; the old image stays on screen
- (void)selectImage:(nullable LCImage*)image;
- (void)selectReference:(nullable LCImage*)image;
@property(nonatomic) BOOL comparesSeparately; // the reference is shown beside the image, so values, statistics and copies are of the image alone instead of the difference
- (void)selectNext:(BOOL)forward;
- (void)advancePlayback; // the next image, without stopping playback (every other selection stops it)
- (void)selectNextReference:(BOOL)forward;
- (nullable LCImage*)visibleImageAt:(NSInteger)index; // clamps past the end, like nthVisibleImage
@property(readonly) NSString* currentChannelGroup;
@property(readonly) NSArray<NSString*>* visibleChannelGroups; // filtered by the part of `filter` after the colon
- (void)selectChannelGroup:(NSString*)group;
- (void)selectNextChannelGroup:(BOOL)forward;
- (void)ungroupCurrentChannelGroup;

// Similar-image groups
- (void)groupSimilarImages; // reads the previews of files that are not decoded yet first, one at a time at low priority; the rows change when it is done
- (void)toggleGroupCollapsed:(NSUInteger)group;
@property(nonatomic) BOOL allGroupsCollapsed;
@property(nonatomic) BOOL groupFilterEnabled;
- (void)selectNeighborGroup:(BOOL)forward;

// View parameters. Setters round like the old setExposure and friends.
@property(nonatomic) float exposure, offset, gamma, brightnessLimit, brightnessRolloff;
@property(nonatomic) BOOL clipToLdr;
@property(nonatomic) LCTonemap tonemap;
@property(nonatomic) LCMetric metric;
@property(nonatomic) LCChannelMask channelMask;
@property(nonatomic) LCInterpolation minFilter, magFilter;
@property(nonatomic) LCWhiteLevelSetting whiteLevelSetting;
@property(nonatomic) float customWhiteLevel;
@property(readonly) float colorMultiplier; // for the shader: white level override / 80 nits, 1 without an override
- (void)setBackgroundRed:(float)r green:(float)g blue:(float)b alpha:(float)a; // straight alpha, linear
- (void)getBackgroundRed:(float*)r green:(float*)g blue:(float*)b alpha:(float*)a;
@property(nonatomic) BOOL hasCrop;
@property(nonatomic) CGRect crop; // display window coordinates of the current image; sets hasCrop
- (void)normalizeExposureAndOffset;
- (void)resetViewParameters; // exposure, offset, gamma

// Inspection colour space: affects pixel values and the histogram, never the picture
@property(class, readonly) NSArray<NSString*>* transferNames;
@property(class, readonly) NSArray<NSString*>* primariesNames; // last one is "Custom"
@property(nonatomic) NSInteger inspectionTransfer;
@property(nonatomic) NSInteger inspectionPrimaries;
- (float)inspectionChromaAt:(NSInteger)index; // 0...7: red x, red y, green x, ... white y
- (void)setInspectionChroma:(float)value at:(NSInteger)index;
@property(nonatomic) BOOL inspectionAdaptsWhitePoint, inspectionPremultipliedAlpha;

// Drawing. Returns nil while the texture is being prepared on a worker thread and reports LCChangeTexture when it is ready.
- (nullable LCTexture*)textureForImage:(LCImage*)image channelGroup:(NSString*)group;
@property(readonly) id<MTLTexture> falseColorMap; // 1 row, linear filtering, clamp to edge
- (NSData*)graphicsCommandsForImage:(LCImage*)image; // array of LCGraphicsCommand
- (NSArray<NSString*>*)graphicsTextForImage:(LCImage*)image; // one string per command, empty for commands without text

// Pixel inspection. Values of the current view at a pixel of the image's data window; count = channels of the group. 0 when out of range.
- (NSInteger)readPixelX:(NSInteger)x y:(NSInteger)y image:(LCImage*)image applyInspection:(BOOL)applyInspection into:(float*)values capacity:(NSInteger)capacity;
- (NSInteger)readSRGBBytesX:(NSInteger)x y:(NSInteger)y image:(LCImage*)image into:(uint8_t*)bytes capacity:(NSInteger)capacity;
- (void)colorOfChannel:(NSString*)channel red:(float*)r green:(float*)g blue:(float*)b;
@property(readonly, nullable) LCStatistics* statistics; // nil while computing or with no image; asking starts the work

// Saving and copying what is on screen (crop, tonemap, reference metric included)
- (void)saveCurrentViewToPath:(NSString*)path completion:(void (^)(NSString* _Nullable error))completion; // completion on the main thread
@property(readonly) CGRect shownRegion; // the crop, or everything: in pixels of the current image's data window
- (void)renderReferenceWithCompletion:(void (^)(CGImageRef _Nullable image, CGPoint place))completion; // the part of the reference that lies under shownRegion; place: from its corner
- (void)renderCurrentViewWithCompletion:(void (^)(CGImageRef _Nullable image, NSString* _Nullable error))completion; // sRGB, for the clipboard

// Settings
@property(nonatomic) BOOL playing;
@property(nonatomic) float framesPerSecond;
@property(nonatomic) BOOL watchesFiles;
@property(nonatomic) BOOL autoFit;
@property(nonatomic) BOOL resizesWindowOnLoad;

// For the help window and the benchmark
@property(readonly) NSArray<NSArray<NSString*>*>* networkStatus; // pairs of label and value
@property(readonly) NSString* versionText;
@property(nonatomic) BOOL resting; // nobody is looking: only what is on screen stays in memory, nothing is read ahead. NO: as usual again
@property(readonly) NSUInteger residentPixelBytes, pixelBudgetBytes, textureBytes;
- (uint64_t)sampleHashOfImage:(LCImage*)image; // pixelSampleHash of the resident pixels, 0 when unloaded
@end

NS_ASSUME_NONNULL_END
