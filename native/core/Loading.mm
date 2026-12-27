// Which file is decoded next, and which pixels stay in memory. One rule keeps the Mac responsive however many files are open: only the image
// the user waits for, then its neighbours, are decoded. See Governor.h for how many threads each may take.
#import "SessionInternal.h"
#import <ImageIO/ImageIO.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#include <tev/Common.h>
#include <tev/PixelBudget.h>
#include <tev/ThreadPool.h>
#include <atomic>

using namespace tev;
using namespace std;

static constexpr size_t MAX_DECODES = 2; // one running plus the newest request, so a click never waits for more than one decode
static constexpr size_t MOST_FOUND = 5000; // images taken from one folder: somebody may drop a whole drive
static constexpr int NEIGHBOURS = 2;     // decoded ahead on each side

static const void* pointer(LCImage* i) { return (__bridge const void*)i; }

// Files in a folder that are worth a row. Anything named directly is always tried.
static bool looksLikeImage(const fs::path& path) {
    static const unordered_set<string> known = {
        "acr", "dcm", "dicom", "apng", "avif", "bmp", "cur", "dds", "dng", "exr", "fit", "fits", "gif", "hdr", "heic", "heif", "hif", "ico", "jp2", "jpf", "jpc", "j2k", "j2c",
        "jpm", "mj2", "mjp2", "jpeg", "jpg", "jxl", "jxr", "hdp", "wdp", "ktx", "ktx2", "pam", "pbm", "pfm", "pgm", "pnm", "ppm", "pic", "png", "psd", "qoi", "tga", "tiff", "tif", "webp",
        "arw", "sr2", "srf", "cr2", "cr3", "crw", "nef", "nrw", "raf", "orf", "rw2", "rwl", "pef", "srw", "3fr", "fff", "iiq", "erf", "mef", "mos", "x3f", "kdc", "dcr", "raw", "gpr"};
    const string name = path.filename().string();
    if (name.empty() || name.front() == '.') return false;
    string ext = toLower(path.extension().string());
    if (!ext.empty()) ext.erase(0, 1);
    if (known.contains(ext)) return true;
    UTType* type = ext.empty() ? nil : [UTType typeWithFilenameExtension:ns(ext)];
    return type && [type conformsToType:UTTypeImage];
}

void lucent::eachFile(bool recursive, const fs::path& folder, const function<bool(const fs::directory_entry&)>& f) {
    error_code ec; // the iterators throw from ++ unless they are moved with increment(ec)
    // Not into hidden folders, and not into what only looks like one file in Finder: a photo library, an app.
    static const unordered_set<string> packages = {".app", ".photoslibrary", ".photolibrary", ".aplibrary", ".lrdata", ".lrlibrary", ".cocatalogdb", ".bundle", ".framework", ".rtfd", ".pages", ".key", ".numbers"};
    const auto walk = [&](auto it) {
        for (const decltype(it) end; !ec && it != end; it.increment(ec)) {
            if constexpr (requires { it.disable_recursion_pending(); }) {
                error_code e;
                const string name = it->path().filename().string();
                if (it->is_directory(e) && (name.starts_with('.') || packages.contains(toLower(it->path().extension().string())))) it.disable_recursion_pending();
            }
            if (!f(*it)) return;
        }
    };
    constexpr auto options = fs::directory_options::skip_permission_denied;
    if (recursive) walk(fs::recursive_directory_iterator{folder, options, ec}); else walk(fs::directory_iterator{folder, options, ec});
}

void lucent::find(const string& path, const string& selector, bool recursive, Found& found) {
    error_code ec;
    fs::path file = toPath(path);
    if (const auto absolute = fs::absolute(file, ec); !ec) file = absolute;
    if (!fs::is_directory(file, ec)) {
        found.files.push_back({toString(file), selector});
        return;
    }
    const auto folder = fs::canonical(file, ec);
    if (ec) return;
    auto& watch = found.folders[toString(folder)];
    watch.selectors.insert(selector);
    vector<string> files;
    size_t skipped = 0;
    bool more = false;
    eachFile(recursive, folder, [&](const auto& entry) {
        error_code e;
        if (entry.is_directory(e)) return true;
        const string name = toString(entry.path());
        watch.seen.insert(name);
        if (!looksLikeImage(entry.path())) ++skipped;
        else if (files.size() < MOST_FOUND) files.push_back(name);
        else more = true; // known, so that the watcher does not bring it later
        return watch.seen.size() < 200'000;
    });
    ranges::sort(files, [](const string& a, const string& b) { return naturalCompare(a, b); });
    if (skipped > 0) tlog::info("Skipped {} files in {} that are not images.", skipped, toString(folder));
    if (files.empty()) found.problems.push_back(fmt::format("No images in {}{}.", toString(folder), recursive ? " or in the folders inside it" : ""));
    if (more) found.problems.push_back(fmt::format("{} holds more than {} images. Only that many were opened.", toString(folder), MOST_FOUND));
    for (const auto& f : files) found.files.push_back({f, selector});
}

// Grouping signature from the preview inside the file: about 10 ms instead of a full decode. Worker thread.
optional<ImageSignature> previewSignature(const string& path) {
    @autoreleasepool {
        NSURL* url = [NSURL fileURLWithPath:ns(path)];
        id source = CFBridgingRelease(CGImageSourceCreateWithURL((__bridge CFURLRef)url, nil));
        if (!source) return nullopt;
        NSDictionary* options = @{(id)kCGImageSourceCreateThumbnailFromImageIfAbsent: @YES, (id)kCGImageSourceThumbnailMaxPixelSize: @256,
                                  (id)kCGImageSourceCreateThumbnailWithTransform: @YES};
        id thumbnail = CFBridgingRelease(CGImageSourceCreateThumbnailAtIndex((__bridge CGImageSourceRef)source, 0, (__bridge CFDictionaryRef)options));
        if (!thumbnail) return nullopt;

        // Draw it onto the signature grid, four samples per cell and axis, in linear light like the decoded image.
        constexpr size_t S = 4, N = SIGNATURE_GRID * S;
        vector<float> pixels(N * N * 4);
        id space = CFBridgingRelease(CGColorSpaceCreateWithName(kCGColorSpaceExtendedLinearSRGB));
        CGContextRef context = CGBitmapContextCreate(pixels.data(), N, N, 32, N * 16, (__bridge CGColorSpaceRef)space, kCGImageAlphaPremultipliedLast | kCGBitmapFloatComponents | kCGBitmapByteOrder32Host);
        if (!context) return nullopt;
        CGContextSetInterpolationQuality(context, kCGInterpolationHigh);
        CGContextDrawImage(context, CGRectMake(0, 0, N, N), (__bridge CGImageRef)thumbnail);
        CGContextRelease(context);
        vector<float> cells(SIGNATURE_GRID * SIGNATURE_GRID, 0.0f);
        for (size_t y = 0; y < N; ++y) for (size_t x = 0; x < N; ++x) {
            const float* p = &pixels[(y * N + x) * 4];
            cells[(y / S) * SIGNATURE_GRID + x / S] += 0.2126f * p[0] + 0.7152f * p[1] + 0.0722f * p[2];
        }
        auto signature = signatureFromCells(cells);
        NSDictionary* properties = CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex((__bridge CGImageSourceRef)source, 0, nil));
        NSDictionary* exif = properties[(id)kCGImagePropertyExifDictionary];
        id date = exif[(id)kCGImagePropertyExifDateTimeOriginal], fraction = exif[(id)kCGImagePropertyExifSubsecTimeOriginal];
        if ([date isKindOfClass:NSString.class]) signature.captureTime = parseExifTime(str(date), str([fraction description] ?: @""));
        return signature;
    }
}

@implementation LCSession (Loading)

// ---- opening ----

- (void)addFound:(lucent::Found)found select:(BOOL)select last:(BOOL)last {
    for (auto& [folder, watch] : found.folders) {
        _folders[folder].selectors.merge(watch.selectors);
        _folders[folder].seen.merge(watch.seen);
    }
    for (auto& p : found.problems) [self report:p];
    vector<LCImage*> added;
    added.reserve(found.files.size());
    for (auto& [path, selector] : found.files) added.push_back([[LCImage alloc] initWithPath:std::move(path) selector:std::move(selector)]);
    [self finishAdding:std::move(added) select:select last:last];
}


- (void)finishAdding:(vector<LCImage*>)added select:(BOOL)select last:(BOOL)last { [self finishAdding:std::move(added) select:select last:last quietly:NO]; }
- (void)finishAdding:(vector<LCImage*>)added select:(BOOL)select last:(BOOL)last quietly:(BOOL)quietly {
    if (added.empty()) return;
    for (LCImage* i : added) _images.push_back(i);
    if (_filter.empty() && _groupFilter == 0 && [self anchor]) [self rowsAdded]; else [self rowsChanged];
    if (select || ![self anchor]) {
        LCImage* target = select && last ? added.back() : added.front();
        if (select && !target->visible) { // what was just opened must be seen: a search or the group filter ends here
            _filter.clear();
            _groupFilter = 0;
            [self rowsChanged];
            [self changed:LCChangeSettings];
        }
        if (target->visible) [self choose:target keepPlaying:NO];
        // The first image of an empty list is shown without being asked for, but only an open command brings the window to the front.
        if (!quietly) [self changed:LCChangeOpened | (select ? LCChangeFocus : 0)];
    }
    [self changed:LCChangeProgress];
    [self setNeedsPump];
}

- (void)openPaths:(NSArray<NSString*>*)paths select:(BOOL)select {
    // Folders can sit on a slow or sleeping disk: they are read aside, in the order they were opened.
    static dispatch_queue_t reader = dispatch_queue_create("lucent.folders", dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INITIATED, 0));
    vector<string> list;
    for (NSString* p in paths) list.push_back(str(p));
    const bool recursive = _recursive;
    ++_finding;
    [self changed:LCChangeProgress];
    __weak LCSession* weak = self;
    dispatch_async(reader, ^{
        auto found = make_shared<lucent::Found>();
        for (const auto& p : list) lucent::find(p, "", recursive, *found);
        onMain([weak, found, select] { if (LCSession* s = weak) { --s->_finding; [s changed:LCChangeProgress]; } [weak addFound:std::move(*found) select:select last:NO]; });
    });
}

- (void)openPath:(NSString*)path channelSelector:(NSString*)selector select:(BOOL)select {
    lucent::Found found;
    lucent::find(str(path), str(selector), _recursive, found);
    [self addFound:std::move(found) select:select last:NO];
}

- (LCImage*)openQuietly:(NSString*)path select:(BOOL)select {
    LCImage* image = [[LCImage alloc] initWithPath:str(path) selector:""];
    [self finishAdding:{image} select:select last:YES quietly:YES];
    return image;
}

- (void)reloadImage:(LCImage*)image {
    if (!image || image->closed) return;
    if (!image->image && [self anchor] != image) return; // never read: nothing to refresh
    error_code ec;
    if (!fs::exists(toPath(image->filePath), ec)) {
        [self report:fmt::format("Could not reload {}: the file is gone.", image->title)];
        return;
    }
    image->needsReload = true;
    image->unreadable = false;
    if (ranges::find(_requested, image) == _requested.end()) _requested.push_back(image);
    [self setNeedsPump];
}

// Images whose pixels are not in memory are simply read again when they are shown, so only the ones in memory need work now.
- (void)reloadAllImages {
    for (LCImage* i : vector<LCImage*>{_images}) {
        if (i->image && i->image->pixelsResident()) [self reloadImage:i];
        else i->needsReload = i->image != nullptr;
    }
}

- (void)needPixels:(LCImage*)image {
    if (image->closed || image.pixelsResident || ranges::find(_requested, image) != _requested.end()) return;
    _requested.push_back(image);
    [self setNeedsPump];
}

// ---- scheduling ----

- (void)setNeedsPump {
    if (_pumpScheduled) return;
    _pumpScheduled = true;
    __weak LCSession* weak = self;
    onMain([weak] { LCSession* s = weak; if (s) { s->_pumpScheduled = false; [s pump]; } });
}

static bool wantsDecode(LCImage* i) { return i && !i->closed && !i->unreadable && (i->needsReload || !i->image || !i->image->pixelsResident()); }

- (void)pump {
    if (_stopped) return;
    const auto free = [&](LCImage* i) { return wantsDecode(i) && !_running.contains(pointer(i)); };
    const auto waiting = [&]() -> LCImage* {
        for (LCImage* i : {_pending, _pendingReference, _current, _reference}) if (free(i)) return i;
        for (LCImage* i : _requested) if (free(i)) return i;
        return nil;
    };
    while (_running.size() < MAX_DECODES) {
        LCImage* next = waiting();
        if (!next) break;
        [self decode:next purpose:Purpose::Waiting];
    }

    if (_running.empty() && !_pending && !(_resting && !_sweeping)) { // a grouping that was asked for goes on
        const auto plan = lucent::currentPlan();
        bool held = false;
        if (LCImage* n = _resting ? nil : [self nextNeighbour:free]) {
            if (plan.neighbours) [self decode:n purpose:Purpose::Neighbour]; else held = true;
        } else if (_sweeping) {
            if (plan.sweep) [self sweepOne]; else held = true;
        }
        if (held) [self retryLater]; // the Mac is busy: look again when it may have calmed down
    }
    [self prepareNeighbourTextures];
    [self changed:LCChangeProgress];
}

- (void)retryLater {
    if (_retryScheduled) return;
    _retryScheduled = true;
    __weak LCSession* weak = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        LCSession* s = weak;
        if (s) { s->_retryScheduled = false; [s setNeedsPump]; }
    });
}

// The rows next to the current one: first in the direction of the last step, then on the other side.
- (vector<LCImage*>)nearby:(int)distance {
    vector<LCImage*> result;
    const NSInteger at = [self rowIndexOfImage:_current], n = (NSInteger)_rows.count;
    if (at == NSNotFound) return result;
    for (int d = 1; d <= distance; ++d) for (const int sign : {1, -1}) {
        const NSInteger row = at + d * sign * (_forward ? 1 : -1);
        if (row >= 0 && row < n) result.push_back(_rows[(NSUInteger)row].image);
    }
    return result;
}

static size_t pixelBytes(LCImage* i) { return i && i->image ? i->image->residentPixelBytes() : 0; }

// Neighbours that fit into the memory budget next to what is on screen. A file that was read before has a known size; without it, one that is
// too large would be read and thrown away again without end. The size of a file never read is guessed from the current image.
- (vector<LCImage*>)affordableNeighbours {
    size_t total = 0;
    set<LCImage*> fixed;
    for (LCImage* i : {_current, _reference, _pending, _pendingReference}) if (i && fixed.insert(i).second) total += pixelBytes(i);
    const size_t guess = pixelBytes(_current);
    vector<LCImage*> result;
    for (LCImage* i : [self nearby:NEIGHBOURS]) {
        if (fixed.contains(i)) continue;
        total += i.pixelsResident ? pixelBytes(i) : i->decodedBytes ? i->decodedBytes : guess;
        if (total > _budget) break;
        result.push_back(i);
    }
    return result;
}

- (LCImage*)nextNeighbour:(const function<bool(LCImage*)>&)free {
    for (LCImage* i : [self affordableNeighbours]) if (free(i)) return i;
    return nil;
}

- (void)prepareNeighbourTextures {
    if (_resting) { // nothing ahead of time, but what is no longer shown still goes
        unordered_set<const void*> shown;
        for (LCImage* i : {_current, _reference, _pending, _pendingReference}) if (i) shown.insert(pointer(i));
        [_textures keepOnly:shown];
        return;
    }
    if (!_current || _pending || !_current->image) return;
    unordered_set<const void*> keep{pointer(_current)};
    const size_t limit = lucent::currentPlan().textures;
    for (LCImage* i : {_reference, _pending, _pendingReference}) if (i) keep.insert(pointer(i));
    vector<LCImage*> candidates = [self nearby:1];
    if (_previous && !_previous->closed) candidates.insert(candidates.begin() + (ptrdiff_t)min<size_t>(1, candidates.size()), _previous);
    vector<LCImage*> ahead;
    for (LCImage* i : candidates) if (keep.size() < limit && keep.insert(pointer(i)).second) ahead.push_back(i);
    [_textures keepOnly:keep];
    for (LCImage* i : ahead) {
        if (!i->image || !i->image->pixelsResident()) continue;
        const auto names = i->image->channelsInGroup([self groupFor:i]);
        [_textures prepare:i channels:{names.begin(), names.end()} urgent:NO];
    }
}

- (void)decode:(LCImage*)image purpose:(Purpose)purpose {
    erase(_requested, image);
    _running[pointer(image)] = {image, purpose};
    lucent::currentLoad(); // refreshes the number of threads the decoder may use
    static atomic<int> sCounter{0};
    const int priority = (purpose == Purpose::Waiting ? lucent::PRIORITY_WAITING : lucent::PRIORITY_NEIGHBOUR) + (++sCounter & 0xffffff);
    const bool reload = image->needsReload;
    image->needsReload = false;
    const uint64_t generation = image->generation;
    __weak LCSession* weak = self;
    // An unchanged file can be asked for just this part. A changed one is read whole and the part found by its name, because a file that lost
    // its other parts would otherwise answer with the wrong one under the right name.
    const string part = image->image ? string{image->image->channelSelector()} : image->selector, whole = image->selector;
    const auto known = image->image && !reload ? optional{image->image->fileLastModified()} : nullopt;
    invokeTaskDetached([weak, image, priority, reload, generation, path = toPath(image->filePath), part, whole, known, settings = _loaderSettings, group = _groupChannels]() -> Task<void> {
        co_await ThreadPool::blockingIo().enqueueCoroutine(priority);
        error_code ec;
        const auto before = fs::last_write_time(path, ec);
        const bool hadTime = !ec;
        const bool unchanged = known && fs::last_write_time(path, ec) == *known && !ec;
        shared_ptr<ImageLoadResult> result;
        try {
            result = make_shared<ImageLoadResult>(co_await tryLoadImage(priority, path, unchanged ? part : whole, settings, group));
        } catch (const exception& e) { result = make_shared<ImageLoadResult>(unexpected(ImageLoadError{e.what()})); } // nothing may leave a detached task: it would end the app
        // The time from before the bytes were read: a program that was still writing then is noticed by the watcher.
        if (*result && hadTime) for (const auto& image : **result) image->setFileLastModified(before);
        const bool away = !*result && !fs::exists(path.parent_path(), ec); // the drive was unplugged, or the folder moved
        onMain([weak, image, result, reload, generation, away] { [weak arrived:image result:result reload:reload generation:generation away:away]; });
    });
}

// The image cannot be read now. It keeps its row and is not tried again until the user selects or reloads it.
- (void)gaveUpOn:(LCImage*)image because:(string)message {
    [self report:std::move(message)];
    image->unreadable = true;
    [self dropUpdates:image];
    // A failed reload leaves the old pixels: they can still be shown.
    if (!image.pixelsResident) {
        if (_pendingReference == image) _pendingReference = nil;
        if (_pending == image) { _pending = nil; [self changed:LCChangeSelection]; }
    }
    [self settle]; // a reference or channel group that waited for this image can be shown now
}

- (void)arrived:(LCImage*)image result:(shared_ptr<ImageLoadResult>)result reload:(bool)reload generation:(uint64_t)generation away:(bool)away {
    _running.erase(pointer(image));
    [self setNeedsPump];
    if (image->closed) return;
    if (image->generation != generation) { [self dropUpdates:image]; return; } // replaced over the network meanwhile; what arrived since is already in its pixels

    if (!*result || (*result)->empty()) {
        const string reason = *result ? "it contains no image" : result->error().what();
        if (away) { // every row stays, also one that was never read: the drive may come back
            image->needsReload = reload;
            [self gaveUpOn:image because:fmt::format("The folder {} is not there. Is its drive connected?", toString(toPath(image->filePath).parent_path()))];
            return;
        }
        if (image->image && image->needsReload) return; // the file changed once more meanwhile, and is about to be read again
        if (image->image) { // the row stays: it still has its old data or can be tried again
            image->needsReload = reload; // selecting it asks once more, not only the next change on disk
            [self gaveUpOn:image because:fmt::format("Could not read {} back from disk: {}", image->title, reason)];
        } else {
            [self report:fmt::format("Failed to load {}", *result ? image->title + ": " + reason : reason)];
            [self closeImage:image];
        }
        return;
    }

    auto& parts = **result;
    shared_ptr<Image> mine;
    if (image->image) {
        for (const auto& p : parts) if (p->name() == image->image->name()) mine = p;
        // The row the file was opened with takes the first part of whatever the file holds now; a row for a further part only that part.
        if (!mine && !image->extraPart) {
            mine = parts.front();
            // The first part is gone and the next one has a row already: that row takes over, with what the user did to it.
            for (LCImage* i : vector<LCImage*>{_images}) if (i != image && i->extraPart && i->filePath == image->filePath && [i fullName] == mine->name()) {
                i->extraPart = false;
                i->needsReload = true;
                i->unreadable = false;
                [self closeImage:image];
                [self reloadImage:i];
                return;
            }
        }
        if (!mine) {
            [self gaveUpOn:image because:fmt::format("Could not read {} back from disk: the part is missing.", image->title)];
            return;
        }
        const bool sameFile = !reload && mine->fileLastModified() == image->image->fileLastModified();
        if (sameFile && !image->image->pixelsResident()) {
            if (const auto error = image->image->adoptPixelsFrom(*mine)) {
                [self gaveUpOn:image because:*error];
                return;
            }
            [self pixelsArrived:image];
            return;
        }
    }

    // First decode, reload, or the file changed on disk since it was read.
    const bool reloaded = image->image != nullptr;
    if (!reloaded) mine = parts.front();
    [self adopt:mine into:image];
    if (!image->extraPart) {
        size_t at = (size_t)(ranges::find(_images, image) - _images.begin());
        for (const auto& p : parts) {
            if (p == mine || (reloaded && [self imageNamed:p->name()])) continue; // this part has its row
            LCImage* part = [[LCImage alloc] initWithPath:image->filePath selector:image->selector];
            part->extraPart = true;
            [self insertImage:part at:++at];
            [self adopt:p into:part];
        }
    }
    [self rowsChanged];
    [self pixelsArrived:image];
}

- (void)adopt:(shared_ptr<Image>)fresh into:(LCImage*)image {
    if (auto old = std::move(image->image)) {
        old->setStaleIdCallback({});
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{ (void)old.get(); });
        image->image = fresh;
        [_textures contentChanged:image];
        if (image == _current || image == _reference) [self changed:LCChangeStatistics | LCChangeSelection];
    }
    image->image = fresh;
    image->decodedBytes = fresh->residentPixelBytes();
    ++image->version;
    if (!image->renamed) image->title = [image fullName];
    image->signature = computeSignature(*fresh);
    image->hasSignature = true;
}

- (void)pixelsArrived:(LCImage*)image {
    image->decodedBytes = image->image->residentPixelBytes();
    const auto updates = exchange(image->pendingUpdates, {});
    [self dropUpdates:image];
    for (const auto& update : updates) update();
    if (image == _current && _wantedGroup.empty() && [self groupFor:image] != _group) _wantedGroup = [self groupFor:image]; // new content without the group on screen
    [self settle];
    if (image == _current || image == _reference) [self changed:LCChangeTexture | LCChangeStatistics];
    [self enforceBudget];
}

// A new image under an existing name (IPC CreateImage): the row, its place, caption and group stay.
- (void)replaceImageNamed:(string)name with:(shared_ptr<Image>)fresh select:(BOOL)select {
    LCImage* row = [self imageNamed:name];
    if (row) {
        ++row->generation;
        row->needsReload = row->unreadable = false;
        [self dropUpdates:row];
        [self adopt:fresh into:row];
        [self rowsChanged];
        [self pixelsArrived:row];
        if (select) [self choose:row keepPlaying:NO];
    } else {
        row = [[LCImage alloc] initWithPath:toString(fresh->path()) selector:string{fresh->channelSelector()}];
        [self adopt:fresh into:row];
        [self finishAdding:{row} select:select last:NO];
    }
    if (select) [self changed:LCChangeFocus];
}

// ---- memory ----

- (BOOL)resting { return _resting; }
- (void)setResting:(BOOL)v {
    if (_resting == v) return;
    _resting = v;
    if (v) {
        [self prepareNeighbourTextures];
        [self enforceBudget];
    } else [self setNeedsPump];
}

- (void)enforceBudget {
    const auto plan = lucent::currentPlan();
    unordered_set<const void*> protectedImages;
    for (LCImage* i : {_current, _reference, _pending, _pendingReference}) if (i) protectedImages.insert(pointer(i));
    if (plan.neighbours && !_resting) for (LCImage* i : [self affordableNeighbours]) protectedImages.insert(pointer(i));

    const auto anchor = ranges::find(_images, [self anchor]) - _images.begin();
    vector<PixelBudgetItem> items(_images.size());
    size_t total = 0;
    for (size_t i = 0; i < _images.size(); ++i) {
        LCImage* image = _images[i];
        items[i] = {.bytes = image->image ? image->image->residentPixelBytes() : 0, .protectedItem = protectedImages.contains(pointer(image)), .lastShown = image->lastShown,
                    .distance = (size_t)llabs((long long)i - (long long)anchor)};
        total += items[i].bytes;
    }
    const size_t budget = plan.keepUnprotected && !_resting ? _budget : 0;
    auto freed = make_shared<vector<shared_ptr<PixelBuffer>>>();
    for (const size_t i : evictionOrder(items, budget)) {
        if (total <= budget) break;
        Image& image = *_images[i]->image;
        if (!image.canEvictPixels()) continue;
        for (const auto& g : image.channelGroups()) for (const auto& c : g.channels) if (const auto* channel = image.channel(c)) freed->push_back(channel->dataBuf());
        if (image.evictPixels()) total -= items[i].bytes;
    }
    if (!freed->empty()) dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{ freed->clear(); });
}

- (NSUInteger)residentPixelBytes {
    size_t total = 0;
    for (LCImage* i : _images) if (i->image) total += i->image->residentPixelBytes();
    return total;
}
- (NSUInteger)pixelBudgetBytes { return _budget; }
- (NSUInteger)textureBytes { return _textures.bytes; }
- (NSInteger)systemLoad { return (NSInteger)lucent::currentLoad(); }
- (uint64_t)sampleHashOfImage:(LCImage*)image { return image.pixelsResident ? pixelSampleHash(*image->image) : 0; }

// ---- grouping pass ----

- (void)startSweep {
    _failedPreviews.clear();
    _sweepTotal = [self missingSignatures];
    _sweeping = _sweepTotal > 0;
    if (!_sweeping) [self applyGroups]; else [self setNeedsPump];
}

- (size_t)missingSignatures { return (size_t)ranges::count_if(_images, [&](LCImage* i) { return !i->hasSignature && !_failedPreviews.contains(pointer(i)); }); }

- (void)sweepOne {
    LCImage* next = nil;
    for (LCImage* i : _images) if (!i->hasSignature && !_failedPreviews.contains(pointer(i))) { next = i; break; }
    if (!next) {
        _sweeping = false;
        [self applyGroups];
        [self changed:LCChangeProgress];
        return;
    }
    _running[pointer(next)] = {next, Purpose::Preview};
    __weak LCSession* weak = self;
    const string path = next->filePath;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{ // one file at a time, and only while the Mac is not busy
        const auto signature = previewSignature(path);
        onMain([weak, next, signature] {
            LCSession* s = weak;
            if (!s) return;
            s->_running.erase(pointer(next));
            if (signature && !next->hasSignature) { next->signature = *signature; next->hasSignature = true; }
            if (!signature) s->_failedPreviews.insert(pointer(next)); // stays a single image; selecting it once gives it a signature
            [s setNeedsPump];
        });
    });
}

- (NSUInteger)pendingLoads {
    size_t n = 0;
    for (const auto& [key, job] : _running) n += job.second != Purpose::Preview;
    return n + (_sweeping ? [self missingSignatures] : 0);
}

- (BOOL)opensSubfolders { return _recursive; }
- (void)setOpensSubfolders:(BOOL)v { _recursive = v; }

- (NSString*)activityText {
    if (_finding > 0) return @"Looking for images";
    if (!_sweeping) return nil;
    if (!lucent::currentPlan().sweep) return @"Grouping waits: the Mac is short of memory";
    return [NSString stringWithFormat:@"Grouping: %zu of %zu files", _sweepTotal - min(_sweepTotal, [self missingSignatures]), _sweepTotal];
}

// ---- watching files ----

- (void)updateWatching {
    if (!_watches) {
        if (_watchTimer) dispatch_source_cancel(_watchTimer);
        _watchTimer = nil;
        return;
    }
    if (_watchTimer) return;
    if (!_watchQueue) _watchQueue = dispatch_queue_create("lucent.watch", dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_UTILITY, 0));
    _watchTimer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
    dispatch_source_set_timer(_watchTimer, DISPATCH_TIME_NOW, 500 * NSEC_PER_MSEC, 200 * NSEC_PER_MSEC);
    __weak LCSession* weak = self;
    dispatch_source_set_event_handler(_watchTimer, ^{ [weak watchOnce]; });
    dispatch_resume(_watchTimer);
}

- (void)watchOnce {
    if (_watchBusy) return;
    _watchBusy = true;
    struct Seen { LCImage* image; fs::file_time_type time; uint64_t generation; };
    if (_foldersStale) { // folders whose last image was closed are left alone from now on, unless nothing else is open
        _foldersStale = false;
        if (!_images.empty()) erase_if(_folders, [&](const auto& kv) { return ranges::none_of(_images, [&](LCImage* i) { return i->filePath.starts_with(kv.first); }); });
    }
    if (!_unsettled) _unsettled = make_shared<map<string, pair<uintmax_t, fs::file_time_type>>>();
    const auto unsettled = _unsettled; // only the watch queue uses it
    auto files = make_shared<vector<Seen>>();
    for (LCImage* i : _images) if (i->image) files->push_back({i, i->image->fileLastModified(), i->generation});
    auto folders = make_shared<map<string, FolderWatch>>(_folders);
    const bool recursive = _recursive;
    __weak LCSession* weak = self;
    dispatch_async(_watchQueue, ^{
        // A file counts only when its size and time are the same twice in a row: before that, a program is still writing it.
        map<string, pair<uintmax_t, fs::file_time_type>> waiting;
        const auto settled = [&](const string& path) {
            error_code ec;
            const pair now{fs::file_size(toPath(path), ec), fs::last_write_time(toPath(path), ec)};
            if (ec) return false;
            if (const auto it = unsettled->find(path); it != unsettled->end() && it->second == now) return true;
            waiting[path] = now;
            return false;
        };
        vector<Seen> modified;
        for (const auto& [image, time, generation] : *files) {
            error_code ec;
            const auto now = fs::last_write_time(toPath(image->filePath), ec); // filePath never changes
            if (!ec && now != time && settled(image->filePath)) modified.push_back({image, now, generation});
        }
        vector<pair<string, string>> added; // folder, file
        for (const auto& [folder, watch] : *folders) lucent::eachFile(recursive, toPath(folder), [&](const auto& entry) {
            error_code e;
            const string name = toString(entry.path());
            if (!entry.is_directory(e) && !watch.seen.contains(name) && settled(name)) added.push_back({folder, name});
            return true;
        });
        *unsettled = std::move(waiting);
        onMain([weak, modified, added] {
            LCSession* s = weak;
            if (!s) return;
            s->_watchBusy = false;
            for (const auto& [image, time, generation] : modified) {
                if (image->closed || !image->image || image->generation != generation) continue; // replaced over the network since
                image->image->setFileLastModified(time); // do not schedule the same change twice
                if (image->image->pixelsResident()) [s reloadImage:image]; else { image->needsReload = true; image->unreadable = false; }
            }
            vector<LCImage*> rows;
            for (const auto& [folder, name] : added) {
                if (!s->_folders.contains(folder)) continue; // closed meanwhile
                s->_folders[folder].seen.insert(name);
                if (!looksLikeImage(toPath(name))) continue;
                for (const auto& selector : s->_folders[folder].selectors) rows.push_back([[LCImage alloc] initWithPath:name selector:selector]);
            }
            [s finishAdding:rows select:NO last:NO];
        });
    });
}
@end
