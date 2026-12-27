// View parameters, pixel values, statistics, saving. Logic of ../src/ImageViewer.cpp and ../src/ImageCanvas.cpp.
#import "SessionInternal.h"
#include <tev/Colors.h>
#include <tev/Common.h>
#include <tev/FalseColor.h>
#include <tev/ThreadPool.h>
#include <tev/imageio/ImageSaver.h>

using namespace tev;
using namespace std;

static constexpr array<pair<EWpPrimaries, string_view>, 11> PRIMARIES = {{
    {EWpPrimaries::SRGB, "sRGB"}, {EWpPrimaries::BT2020, "BT.2020"}, {EWpPrimaries::DCIP3, "DCI P3"}, {EWpPrimaries::DisplayP3, "Display P3"},
    {EWpPrimaries::AdobeRGB, "Adobe RGB"}, {EWpPrimaries::ProPhotoRGB, "ProPhoto RGB"}, {EWpPrimaries::NTSC, "NTSC"}, {EWpPrimaries::PAL, "PAL"},
    {EWpPrimaries::PALM, "PAL-M"}, {EWpPrimaries::Film, "Generic Film"}, {EWpPrimaries::CIE1931XYZ, "CIE 1931 XYZ"},
}};
static constexpr array<pair<ituth273::ETransfer, string_view>, 13> TRANSFERS = {{
    {ituth273::ETransfer::Linear, "Linear"}, {ituth273::ETransfer::SRGB, "sRGB"}, {ituth273::ETransfer::PQ, "PQ"}, {ituth273::ETransfer::HLG, "HLG"},
    {ituth273::ETransfer::Gamma22, "Gamma 2.2"}, {ituth273::ETransfer::Gamma28, "Gamma 2.8"}, {ituth273::ETransfer::Log100, "Log100"},
    {ituth273::ETransfer::Log100Sqrt10, "Log100 Sqrt10"}, {ituth273::ETransfer::BT709, "BT.709/601/2020"}, {ituth273::ETransfer::BT1361Extended, "BT.1361 Ext."},
    {ituth273::ETransfer::SMPTE240, "SMPTE 240M"}, {ituth273::ETransfer::SMPTE428, "SMPTE ST 428-1"}, {ituth273::ETransfer::IEC61966_2_4, "IEC 61966-2-4"},
}};
static constexpr float SYSTEM_WHITE_NITS = 80; // what the old window library reported on macOS

static nanogui::Color premultiplied(const float (&c)[4]) { return {c[0] * c[3], c[1] * c[3], c[2] * c[3], c[3]}; }

@implementation LCSession (View)

#define VIEW_FLOAT(getter, setter, field, decimals) \
    - (float)getter { return _view.field; } \
    - (void)setter:(float)value { _view.field = tev::round(value, decimals); [self changed:LCChangeView]; }
VIEW_FLOAT(exposure, setExposure, exposure, 1.0f)
VIEW_FLOAT(offset, setOffset, offset, 2.0f)
VIEW_FLOAT(gamma, setGamma, gamma, 2.0f)
VIEW_FLOAT(brightnessLimit, setBrightnessLimit, brightnessLimit, 2.0f)
VIEW_FLOAT(brightnessRolloff, setBrightnessRolloff, brightnessRolloff, 2.0f)

#define VIEW_VALUE(type, getter, setter, field, flags) \
    - (type)getter { return (type)_view.field; } \
    - (void)setter:(type)value { _view.field = (decltype(_view.field))value; [self changed:flags]; }
VIEW_VALUE(BOOL, clipToLdr, setClipToLdr, clipToLdr, LCChangeView)
VIEW_VALUE(LCTonemap, tonemap, setTonemap, tonemap, LCChangeView)
VIEW_VALUE(LCMetric, metric, setMetric, metric, LCChangeView | LCChangeStatistics)
VIEW_VALUE(LCChannelMask, channelMask, setChannelMask, mask, LCChangeView)
VIEW_VALUE(LCInterpolation, minFilter, setMinFilter, minFilter, LCChangeView)
VIEW_VALUE(LCInterpolation, magFilter, setMagFilter, magFilter, LCChangeView)
VIEW_VALUE(LCWhiteLevelSetting, whiteLevelSetting, setWhiteLevelSetting, whiteLevelSetting, LCChangeView)
VIEW_VALUE(float, customWhiteLevel, setCustomWhiteLevel, customWhiteLevel, LCChangeView)

- (float)colorMultiplier {
    float level = 0;
    if (_view.whiteLevelSetting == LCWhiteLevelCustom) level = _view.customWhiteLevel;
    if (_view.whiteLevelSetting == LCWhiteLevelImage) level = _current ? _current.whiteLevel : DEFAULT_IMAGE_WHITE_LEVEL;
    return level > 0 ? level / SYSTEM_WHITE_NITS : 1.0f;
}

- (void)setBackgroundRed:(float)r green:(float)g blue:(float)b alpha:(float)a {
    const float c[4] = {r, g, b, a};
    copy(begin(c), end(c), begin(_view.background));
    [self changed:LCChangeView];
}
- (void)getBackgroundRed:(float*)r green:(float*)g blue:(float*)b alpha:(float*)a { *r = _view.background[0]; *g = _view.background[1]; *b = _view.background[2]; *a = _view.background[3]; }

- (BOOL)hasCrop { return _view.crop.has_value(); }
- (void)setHasCrop:(BOOL)value {
    if (!value) _view.crop = nullopt;
    else if (!_view.crop && _current && _current->image) _view.crop = Box2i{{0, 0}, _current->image->displaySize()};
    [self changed:LCChangeView | LCChangeStatistics];
}
- (CGRect)crop { return _view.crop ? CGRectMake(_view.crop->min.x(), _view.crop->min.y(), _view.crop->size().x(), _view.crop->size().y()) : CGRectZero; }
- (void)setCrop:(CGRect)r {
    _view.crop = Box2i{{(int)CGRectGetMinX(r), (int)CGRectGetMinY(r)}, {(int)CGRectGetMaxX(r), (int)CGRectGetMaxY(r)}};
    [self changed:LCChangeView | LCChangeStatistics];
}
- (Box2i)cropInImage {
    if (!_current || !_current->image) return Box2i{0};
    // Counted from the corner of the display window, as the crop is. (tev passes displayWindow() itself, which adds its origin twice.)
    const auto region = _current->image->toImageCoords(_view.crop ? *_view.crop : Box2i{{0, 0}, _current->image->displayWindow().size()});
    return region.isValid() ? region : Box2i{0};
}

- (void)resetViewParameters { self.exposure = 0; self.offset = 0; self.gamma = 2.2f; }

- (void)normalizeExposureAndOffset {
    LCImage* image = _current;
    if (!image || !image.pixelsResident) return;
    const string group = _group;
    auto channels = make_shared<vector<Channel>>();
    // Transparency is no brightness: with it, a picture with an alpha channel always reached 1 already and nothing was stretched.
    const auto names = image->image->channelsInGroup(group);
    const bool onlyAlpha = ranges::all_of(names, [](const string& n) { return Channel::isAlpha(n); });
    for (const auto& name : names) if (const auto* c = image->image->channel(name); c && (onlyAlpha || !Channel::isAlpha(name))) channels->push_back(*c); // shares the pixels
    __weak LCSession* weak = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        float minimum = numeric_limits<float>::infinity(), maximum = -minimum;
        for (const auto& c : *channels) {
            const auto [lo, hi, mean] = c.minMaxMean();
            maximum = max(maximum, hi);
            minimum = min(minimum, lo);
        }
        channels->clear();
        onMain([weak, image, group, minimum, maximum] {
            LCSession* s = weak;
            if (!s || s->_current != image || s->_group != group || !isfinite(minimum) || !isfinite(maximum) || maximum <= minimum) return; // one flat value cannot be stretched
            const float factor = 1.0f / (maximum - minimum);
            s.exposure = log2(factor);
            s.offset = -minimum * factor;
        });
    });
}

// ---- inspection colour space ----

- (NSInteger)inspectionTransfer { return (NSInteger)_view.transfer; }
- (void)setInspectionTransfer:(NSInteger)i { if (i >= 0 && i < (NSInteger)TRANSFERS.size()) { _view.transfer = (size_t)i; [self changed:LCChangeView | LCChangeStatistics]; } }
- (NSInteger)inspectionPrimaries {
    for (size_t i = 0; i < PRIMARIES.size(); ++i) if (_view.chroma == chroma(PRIMARIES[i].first)) return (NSInteger)i;
    return (NSInteger)PRIMARIES.size(); // custom
}
- (void)setInspectionPrimaries:(NSInteger)i { if (i >= 0 && i < (NSInteger)PRIMARIES.size()) { _view.chroma = chroma(PRIMARIES[(size_t)i].first); [self changed:LCChangeView | LCChangeStatistics]; } }
- (float)inspectionChromaAt:(NSInteger)i { return i >= 0 && i < 8 ? _view.chroma[(size_t)i / 2][i % 2] : 0; }
- (void)setInspectionChroma:(float)value at:(NSInteger)i { if (i >= 0 && i < 8) { _view.chroma[(size_t)i / 2][i % 2] = value; [self changed:LCChangeView | LCChangeStatistics]; } }
- (BOOL)inspectionAdaptsWhitePoint { return _view.adaptWhite; }
- (void)setInspectionAdaptsWhitePoint:(BOOL)v { _view.adaptWhite = v; [self changed:LCChangeView | LCChangeStatistics]; }
- (BOOL)inspectionPremultipliedAlpha { return _view.premultiplied; }
- (void)setInspectionPremultipliedAlpha:(BOOL)v { _view.premultiplied = v; [self changed:LCChangeView | LCChangeStatistics]; }

// ---- pixel values ----

- (vector<float>)rawValuesX:(NSInteger)x y:(NSInteger)y image:(LCImage*)image hasAlpha:(bool&)hasAlpha {
    vector<float> values;
    if (!image.pixelsResident) return values;
    const Image& img = *image->image;
    const auto span = img.channelsInGroup([self groupFor:image]);
    vector<string> channels(span.begin(), span.end());
    channels.erase(unique(channels.begin(), channels.end()), channels.end());
    hasAlpha = channels.size() > 1 && Channel::isAlpha(channels.back());
    for (const auto& c : channels) { const Channel* channel = img.channel(c); values.push_back(channel ? channel->evalOrZero({(int)x, (int)y}) : 0.0f); }

    if (LCImage* other = image == _current ? [self comparedReference] : nil) {
        // Both images are centred on the display window of the selected one, so the same screen point is another pixel in the reference.
        const Image& ref = *other->image;
        const auto window = img.displayWindow();
        const nanogui::Vector2f shift = (nanogui::Vector2f{ref.size()} - nanogui::Vector2f{img.size()}) * 0.5f + img.centerDisplayOffset(window) - ref.centerDisplayOffset(window);
        const nanogui::Vector2i at{(int)floor((float)x + 0.5f + shift.x()), (int)floor((float)y + 0.5f + shift.y())};
        for (size_t i = 0; i < values.size(); ++i) {
            const bool alpha = Channel::isAlpha(channels[i]);
            const Channel* c = ref.channel(channels[i]);
            const float other = c ? c->evalOrZero(at) : alpha && ref.contains(at) ? 1.0f : 0.0f;
            values[i] = alpha ? 0.5f * (values[i] + other) : applyMetric(values[i], other, _view.metric);
        }
    }
    return values;
}

- (void)inspect:(vector<float>&)values hasAlpha:(bool)hasAlpha {
    if (values.empty()) return;
    const auto transfer = TRANSFERS[_view.transfer].first;
    const size_t colors = values.size() - (hasAlpha ? 1 : 0);
    const float alpha = hasAlpha && !_view.premultiplied ? values.back() : 1.0f, factor = alpha == 0 ? 0.0f : 1.0f / alpha;
    if (colors >= 3) {
        const auto matrix = convertColorspaceMatrix(rec709Chroma(), _view.chroma, _view.adaptWhite ? ERenderingIntent::RelativeColorimetric : ERenderingIntent::AbsoluteColorimetric);
        nanogui::Vector3f rgb;
        for (size_t c = 0; c < 3; ++c) rgb[c] = values[c] * factor;
        rgb = ituth273::transferRgb(transfer, matrix * rgb);
        for (size_t c = 0; c < 3; ++c) values[c] = rgb[c];
    } else {
        for (size_t c = 0; c < colors; ++c) values[c] = ituth273::transferComponent(transfer, values[c] * factor);
    }
}

- (NSInteger)readPixelX:(NSInteger)x y:(NSInteger)y image:(LCImage*)image applyInspection:(BOOL)apply into:(float*)out capacity:(NSInteger)capacity {
    bool hasAlpha = false;
    auto values = [self rawValuesX:x y:y image:image hasAlpha:hasAlpha];
    if (apply) [self inspect:values hasAlpha:hasAlpha];
    const auto n = min<size_t>(values.size(), (size_t)max<NSInteger>(capacity, 0));
    copy_n(values.begin(), n, out);
    return (NSInteger)n;
}

- (NSInteger)readSRGBBytesX:(NSInteger)x y:(NSInteger)y image:(LCImage*)image into:(uint8_t*)out capacity:(NSInteger)capacity {
    bool hasAlpha = false;
    const auto values = [self rawValuesX:x y:y image:image hasAlpha:hasAlpha];
    const auto n = min<size_t>(values.size(), (size_t)max<NSInteger>(capacity, 0));
    for (size_t i = 0; i < n; ++i) {
        const float v = hasAlpha && i == values.size() - 1 ? values[i] : ituth273::linearToSrgb(values[i]);
        out[i] = (uint8_t)(clamp(v, 0.0f, 1.0f) * 255 + 0.5f);
    }
    return (NSInteger)n;
}

- (void)colorOfChannel:(NSString*)channel red:(float*)r green:(float*)g blue:(float*)b {
    const auto c = Channel::color(str(channel), true);
    *r = c.r(); *g = c.g(); *b = c.b();
}

// ---- drawing ----

- (LCTexture*)textureForImage:(LCImage*)image channelGroup:(NSString*)group {
    if (!image || image->closed) return nil;
    const auto channels = [self channelsOf:image group:str(group)];
    LCTexture* texture = [_textures readyTextureFor:image channels:channels];
    if (!texture) [_textures prepare:image channels:channels urgent:YES];
    return texture;
}

- (id<MTLTexture>)falseColorMap {
    if (!_colorMap) {
        const auto data = colormap::turbo();
        auto* d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA32Float width:data.size() / 4 height:1 mipmapped:NO];
        _colorMap = [_device newTextureWithDescriptor:d];
        [_colorMap replaceRegion:MTLRegionMake2D(0, 0, d.width, 1) mipmapLevel:0 withBytes:data.data() bytesPerRow:data.size() * sizeof(float)];
    }
    return _colorMap;
}

- (NSData*)graphicsCommandsForImage:(LCImage*)image {
    NSMutableData* data = [NSMutableData data];
    if (!image || !image->image) return data;
    for (const auto& c : image->image->vgCommands()) {
        LCGraphicsCommand out{.type = (int32_t)c.type(), .count = (int32_t)min<size_t>(c.size(), 8)};
        for (int i = 0; i < out.count; ++i) out.data[i] = c.data((size_t)i);
        [data appendBytes:&out length:sizeof(out)];
    }
    return data;
}

- (NSArray<NSString*>*)graphicsTextForImage:(LCImage*)image {
    NSMutableArray* list = [NSMutableArray array];
    if (image && image->image) for (const auto& c : image->image->vgCommands()) [list addObject:ns(c.stringData())];
    return list;
}

// ---- statistics ----

- (string)keyForStatistics {
    if (!_current.pixelsResident) return "";
    string key = fmt::format("{}|{}|{}|{}|{}|{}", _current->image->id(), _group, _view.transfer, _view.chroma, _view.adaptWhite, _view.premultiplied);
    if (LCImage* other = [self comparedReference]) key += fmt::format("|{}|{}", other->image->id(), (int)_view.metric);
    if (_view.crop) key += fmt::format("|{}{}", _view.crop->min, _view.crop->max);
    return key;
}

- (LCStatistics*)statistics {
    const string key = [self keyForStatistics];
    if (key.empty()) return nil;
    if (_statistics && _statisticsKey == key) return _statistics;
    // Wait until the selection has rested for a moment: flipping through a list must not start a full scan of every image.
    if (!_statisticsScheduled) {
        _statisticsScheduled = true;
        __weak LCSession* weak = self;
        [self statisticsSoon:key session:weak];
    }
    return nil;
}

- (void)statisticsSoon:(string)key session:(__weak LCSession*)weak {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 80 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        LCSession* s = weak;
        if (!s || s->_stopped) return;
        const string now = [s keyForStatistics];
        if (now.empty()) { s->_statisticsScheduled = false; return; }
        if (now != key) { [s statisticsSoon:now session:weak]; return; }
        [s computeStatistics:key];
    });
}

- (void)computeStatistics:(string)key {
    LCImage* const other = [self comparedReference];
    __weak LCSession* weak = self;
    invokeTaskDetached([weak, key, image = _current->image, reference = other ? other->image : nullptr, pin = _current->image->pinPixels(),
                        pin2 = other ? other->image->pinPixels() : nullptr, group = _group, metric = _view.metric, region = [self cropInImage],
                        chroma = _view.chroma, transfer = TRANSFERS[_view.transfer].first, adapt = _view.adaptWhite, premult = _view.premultiplied]() mutable -> Task<void> {
        constexpr int priority = 1; // utility class: nobody waits for the histogram
        co_await ThreadPool::global().enqueueCoroutine(priority);
        shared_ptr<lucent::Statistics> result;
        try {
            result = co_await lucent::computeStatistics(image, reference, group, metric, region, chroma, transfer, adapt, premult, priority);
        } catch (const exception& e) { tlog::error("Statistics: {}", e.what()); }
        pin.reset();
        pin2.reset();
        onMain([weak, key, result] {
            LCSession* s = weak;
            if (!s) return;
            s->_statisticsScheduled = false;
            if (result) { s->_statistics = [[LCStatistics alloc] initWithStatistics:*result]; s->_statisticsKey = key; }
            if (result) [s changed:LCChangeStatistics];
        });
    });
}

// ---- IPC updates ----

- (void)updateImage:(LCImage*)image channel:(string_view)channel bounds:(Box2i)bounds data:(span<const float>)data select:(BOOL)select {
    const bool resident = image.pixelsResident;
    // Kept until the pixels are there, in the order of arrival, up to a limit for all images together. While the file is being read again, an
    // update goes into the old pixels at once and into the new ones when they come.
    if ([self isBeingRead:image]) {
        if (_queuedBytes + data.size_bytes() > _budget / 2) {
            tlog::warning("Too many updates for images that are not read yet; one for {} is lost.", image->title);
        } else {
            image->pendingUpdateBytes += data.size_bytes();
            _queuedBytes += data.size_bytes();
            __weak LCSession* weak = self;
            image->pendingUpdates.push_back([weak, image, channel = string{channel}, bounds, copy = vector<float>{data.begin(), data.end()}, select, resident] { [weak updateImage:image channel:channel bounds:bounds data:copy select:select && !resident]; });
        }
        if (!resident) {
            image->unreadable = false;
            [self needPixels:image];
            return;
        }
    }
    image->image->updateChannel(channel, bounds, data);
    [_textures contentChanged:image];
    if (select) [self choose:image keepPlaying:NO];
    // New statistics at most every 200 ms, however many tiles arrive.
    const bool scheduled = !_toBump.empty();
    _toBump.insert(image);
    if (scheduled) return;
    __weak LCSession* weak = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 200 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        LCSession* s = weak;
        if (!s) return;
        for (LCImage* i : exchange(s->_toBump, {})) if (!i->closed && i->image) i->image->bumpId();
        [s changed:LCChangeStatistics];
    });
}

// ---- saving ----

- (void)saveCurrentViewToPath:(NSString*)path completion:(void (^)(NSString*))completion {
    if (!_current.pixelsResident) { completion(@"There is no image to save."); return; }
    LCImage* const other = [self comparedReference];
    ++_saving;
    __weak LCSession* weak = self;
    // Held from now on, so what is saved is what was on screen when it was asked for.
    const auto image = _current->image, reference = other ? other->image : nullptr;
    const auto hold = image->pinPixels(), hold2 = reference ? reference->pinPixels() : nullptr;
    const auto region = [self cropInImage];
    const auto v = _view;
    const auto group = _group;
    const auto target = toPath(str(path));
    [self exportNext:^{
        (void)hold; (void)hold2;
    invokeTaskDetached([weak, image, reference, pin = image->pinPixels(), pin2 = reference ? reference->pinPixels() : nullptr, region, v, group, target, completion]() mutable -> Task<void> {
        constexpr int priority = numeric_limits<int>::max() - 1;
        co_await ThreadPool::global().enqueueCoroutine(priority);
        string error;
        try {
            co_await image->save(target, reference, region, group, v.metric, (EChannelMask)v.mask, premultiplied(v.background), v.tonemap, v.gamma, v.exposure, v.offset, priority);
        } catch (const exception& e) { error = e.what(); }
        pin.reset();
        pin2.reset();
        onMain([weak, completion, error] { LCSession* s = weak; if (s) --s->_saving; completion(error.empty() ? nil : ns(error)); [s exportDone]; });
    });
    }];
}

- (BOOL)isSaving { return _saving > 0; }
- (void)exportNext:(dispatch_block_t)start {
    _exports.push_back(start);
    if (!_exporting) { _exporting = true; [self exportDone]; }
}
- (void)exportDone {
    if (_exports.empty()) { _exporting = false; return; }
    dispatch_block_t next = _exports.front();
    _exports.pop_front();
    next();
}

- (CGRect)shownRegion {
    const auto r = [self cropInImage];
    return CGRectMake(r.min.x(), r.min.y(), r.size().x(), r.size().y());
}

- (void)renderCurrentViewWithCompletion:(void (^)(CGImageRef, NSString*))completion {
    const auto region = [self cropInImage];
    if (!_current.pixelsResident || region.size().x() <= 0 || region.size().y() <= 0) { completion(nil, @"There is no image to copy."); return; }
    [self render:_current reference:[self comparedReference] region:region group:_group completion:completion];
}

- (void)renderReferenceWithCompletion:(void (^)(CGImageRef, CGPoint))completion {
    if (!_current.pixelsResident || !_reference.pixelsResident) { completion(nil, CGPointZero); return; }
    // The same shift as on screen: both images are centred on the display window of the selected one.
    const Image &img = *_current->image, &ref = *_reference->image;
    const auto window = img.displayWindow();
    const nanogui::Vector2f shift = (nanogui::Vector2f{ref.size()} - nanogui::Vector2f{img.size()}) * 0.5f + img.centerDisplayOffset(window) - ref.centerDisplayOffset(window);
    const nanogui::Vector2i offset{(int)floor(0.5f + shift.x()), (int)floor(0.5f + shift.y())};
    const Box2i wanted = [self cropInImage];
    const Box2i region{nanogui::max(wanted.min + offset, nanogui::Vector2i{0, 0}), nanogui::min(wanted.max + offset, ref.size())};
    if (region.size().x() <= 0 || region.size().y() <= 0) { completion(nil, CGPointZero); return; }
    const CGPoint place = CGPointMake(region.min.x() - offset.x() - wanted.min.x(), region.min.y() - offset.y() - wanted.min.y());
    // On screen the reference is drawn with the channels of the selected image. A single channel of an ungrouped image is a group there, but not yet here.
    if (_reference->image->channelsInGroup(_group).empty() && img.channelsInGroup(_group).size() == 1 && _reference->image->channel(img.channelsInGroup(_group).front())) {
        for (const auto& g : _reference->image->channelGroups()) if (ranges::find(g.channels, img.channelsInGroup(_group).front()) != g.channels.end()) { _reference->image->ungroup(string{g.name}); break; }
    }
    if (_reference->image->channelsInGroup(_group).empty()) { completion(nil, CGPointZero); return; } // it has none of these channels: black, as on screen
    [self render:_reference reference:nil region:region group:_group completion:^(CGImageRef image, NSString*) { completion(image, place); }];
}

- (void)render:(LCImage*)shown reference:(LCImage*)other region:(Box2i)region group:(string)group completion:(void (^)(CGImageRef, NSString*))completion {
    const auto image = shown->image, reference = other ? other->image : nullptr;
    const auto hold = image->pinPixels(), hold2 = reference ? reference->pinPixels() : nullptr;
    const auto v = _view;
    __weak LCSession* weak = self;
    [self exportNext:^{
        (void)hold; (void)hold2;
    invokeTaskDetached([weak, image, reference, pin = image->pinPixels(), pin2 = reference ? reference->pinPixels() : nullptr, region, v, group, completion]() mutable -> Task<void> {
        constexpr int priority = numeric_limits<int>::max() - 1;
        co_await ThreadPool::global().enqueueCoroutine(priority);
        id result = nil;
        string error;
        try {
            const auto data = co_await image->getRgbaLdrImageData(reference, region, group, v.metric, (EChannelMask)v.mask, premultiplied(v.background), true, v.tonemap, v.gamma, v.exposure, v.offset, priority);
            const size_t w = (size_t)region.size().x(), h = (size_t)region.size().y();
            if (data.size() < w * h * 4) throw runtime_error{"The image has no channels to show."};
            NSData* bytes = [NSData dataWithBytes:data.data() length:w * h * 4];
            id provider = CFBridgingRelease(CGDataProviderCreateWithCFData((__bridge CFDataRef)bytes)), space = CFBridgingRelease(CGColorSpaceCreateWithName(kCGColorSpaceSRGB));
            result = CFBridgingRelease(CGImageCreate(w, h, 8, 32, w * 4, (__bridge CGColorSpaceRef)space, kCGImageAlphaLast | kCGBitmapByteOrder32Big, (__bridge CGDataProviderRef)provider, nil, false, kCGRenderingIntentDefault));
        } catch (const exception& e) { error = e.what(); }
        pin.reset();
        pin2.reset();
        onMain([weak, completion, result, error] { completion((__bridge CGImageRef)result, error.empty() ? nil : ns(error)); [weak exportDone]; });
    });
    }];
}
@end

NSArray<NSString*>* transferNameList() { NSMutableArray* a = [NSMutableArray array]; for (const auto& t : TRANSFERS) [a addObject:ns(t.second)]; return a; }
NSArray<NSString*>* primariesNameList() { NSMutableArray* a = [NSMutableArray array]; for (const auto& p : PRIMARIES) [a addObject:ns(p.second)]; [a addObject:@"Custom"]; return a; }
