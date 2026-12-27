// Image list, selection, filter, channel groups and similar-image groups. Logic of ../src/ImageViewer.cpp without its widgets.
#import "SessionInternal.h"
#include <tev/Common.h>
#include <numeric>
#include <regex>

using namespace tev;
using namespace std;

namespace {
// matchesFuzzyOrRegex() compiles the expression for every name; with 1,000 rows that alone would take longer than a frame.
struct Matcher {
    string_view text;
    bool useRegex;
    optional<regex> expression;
    Matcher(string_view t, bool r) : text{t}, useRegex{r} {
        if (useRegex && !text.empty()) {
            try { expression.emplace(string{text}, regex_constants::ECMAScript | regex_constants::icase); } catch (const regex_error&) {}
        }
    }
    bool operator()(string_view name) const {
        if (!useRegex) return matchesFuzzy(name, text);
        if (text.empty()) return true;
        if (!expression) return false;
        try { return regex_search(name.begin(), name.end(), *expression); } catch (const regex_error&) { return false; } // too complex for this name
    }
};
pair<string, string> splitFilter(const string& filter) {
    const auto colon = filter.find_last_of(':');
    return colon == string::npos ? pair{filter, string{}} : pair{filter.substr(0, colon), filter.substr(colon + 1)};
}
}

@implementation LCSession (List)

- (LCImage*)anchor { return _pending ?: _current; }
- (LCImage*)comparedReference { return _separate || _reference == _current || !_reference.pixelsResident ? nil : _reference; }
- (BOOL)comparesSeparately { return _separate; }
- (void)setComparesSeparately:(BOOL)v { if (_separate != v) { _separate = v; [self changed:LCChangeView | LCChangeStatistics]; } }
- (LCImage*)previousImage { return _previous; }

- (BOOL)isBeingRead:(LCImage*)image { return !image.pixelsResident || _running.contains((__bridge const void*)image) || (image->needsReload && !image->unreadable); }

// Also breaks the circle of an image that owns updates that own the image.
- (void)dropUpdates:(LCImage*)image {
    _queuedBytes -= min(_queuedBytes, image->pendingUpdateBytes);
    image->pendingUpdateBytes = 0;
    image->pendingUpdates.clear();
}

- (LCImage*)imageNamed:(string_view)name {
    for (LCImage* i : _images) if ([i fullName] == name) return i;
    return nil;
}

- (string)groupFor:(LCImage*)image {
    const string& wanted = _wantedGroup.empty() ? _group : _wantedGroup;
    if (!image->image || image->image->channelGroups().empty()) return "";
    // The group part of the filter decides first: what it hides must not be shown.
    const auto parts = splitFilter(_filter);
    const Matcher match{parts.second, _regex};
    const auto groups = image->image->channelGroups();
    for (const auto& g : groups) if (g.name == wanted && match(g.name)) return wanted;
    for (const auto& g : groups) if (match(g.name)) return g.name;
    return groups.front().name;
}

- (vector<string>)channelsOf:(LCImage*)image group:(string_view)group {
    // A reference is drawn with the channels of the selected image; the ones it lacks get default values.
    LCImage* source = image == _reference && _current && _current->image ? _current : image;
    if (!source->image) return {};
    const auto channels = source->image->channelsInGroup(group);
    return {channels.begin(), channels.end()};
}

// ---- rows ----

- (void)rowsAdded {
    if (_rowsDirty) return;
    _rowsDirty = true;
    __weak LCSession* weak = self;
    onMain([weak] { LCSession* s = weak; if (s && s->_rowsDirty) [s rowsChanged]; });
}

- (void)rowsChanged {
    _rowsDirty = false;
    const auto [imagePart, groupPart] = splitFilter(_filter);
    const Matcher matchImage{imagePart, _regex}, matchGroup{groupPart, _regex};
    for (LCImage* i : _images) {
        bool match = matchImage(i->title);
        if (match && i->image && !groupPart.empty()) {
            match = ranges::any_of(i->image->channelGroups(), [&](const auto& g) { return matchGroup(g.name); });
        }
        i->visible = match && (_groupFilter == 0 || i->group == _groupFilter);
        i->behind = false;
    }

    // A collapsed group keeps one row: the current image if it belongs to the group, else the first member.
    unordered_map<size_t, LCImage*> representative;
    unordered_map<size_t, size_t> members;
    LCImage* const selected = [self anchor];
    if (!_collapsed.empty()) {
        for (LCImage* i : _images) {
            if (i->group == 0 || !i->visible || !_collapsed.contains(i->group)) continue;
            if (!representative.contains(i->group) || i == selected) representative[i->group] = i;
            ++members[i->group];
        }
        for (LCImage* i : _images) {
            if (i->visible && i->group != 0 && representative.contains(i->group) && representative[i->group] != i) { i->visible = false; i->behind = true; }
        }
    }

    vector<LCImage*> visible;
    for (LCImage* i : _images) if (i->visible) visible.push_back(i);

    // The part that tells the names apart: without the common start and end of all visible names, in whole UTF-8 characters.
    size_t begin = 0, end = 0;
    if (visible.size() > 1) {
        const string& first = visible.front()->title;
        begin = first.size();
        end = first.size();
        for (LCImage* i : visible) {
            const string& t = i->title;
            size_t b = 0, e = 0;
            while (b < begin && b < t.size() && t[b] == first[b]) ++b;
            while (e < end && e < t.size() && t[t.size() - 1 - e] == first[first.size() - 1 - e]) ++e;
            begin = b;
            end = e;
        }
        const auto continuation = [](char c) { return ((unsigned char)c & 0xc0) == 0x80; };
        while (begin > 0 && begin < first.size() && continuation(first[begin])) --begin;
        while (end > 0 && continuation(first[first.size() - end])) --end;
    }

    NSMutableArray* rows = [NSMutableArray arrayWithCapacity:visible.size()];
    unordered_set<size_t> seen;
    NSUInteger number = 0;
    for (LCImage* i : visible) {
        const string& t = i->title;
        // One image: its file name. Several: the part that differs, extended to the whole word or number.
        const auto slash = t.find_last_of('/');
        size_t from = visible.size() > 1 ? min(begin, t.size()) : slash == string::npos ? 0 : slash + 1, to = visible.size() > 1 ? max(from, t.size() - min(end, t.size())) : t.size();
        const auto word = [&](size_t k) { return isalnum((unsigned char)t[k]) != 0; };
        if (visible.size() > 1 && from < to) {
            if (word(from)) while (from > 0 && word(from - 1)) --from;
            if (word(to - 1)) while (to < t.size() && word(to)) ++to;
        }
        const NSUInteger location = ns(string_view{t}.substr(0, from)).length, length = ns(string_view{t}.substr(from, to - from)).length;
        const bool collapsed = i->group != 0 && _collapsed.contains(i->group);
        [rows addObject:[[LCRow alloc] initWithImage:i number:++number unique:NSMakeRange(location, length) hidden:collapsed ? members[i->group] - 1 : 0
                                                head:i->group != 0 && seen.insert(i->group).second collapsed:collapsed]];
    }
    _rows = rows;
    [self changed:LCChangeRows];

    // Keep something visible selected, as the old filter did.
    if (selected && !selected->visible) {
        if (visible.empty()) { _hiddenByFilter = selected; _unselected = true; }
        [self choose:visible.empty() ? nil : visible.front() keepPlaying:NO];
    } else if (!selected && _unselected && !visible.empty()) { // the search is over: back to the picture that was there
        LCImage* back = _hiddenByFilter && !_hiddenByFilter->closed && _hiddenByFilter->visible ? _hiddenByFilter : visible.front();
        [self choose:back keepPlaying:NO];
    }
    if (_reference && !matchImage([_reference fullName])) [self selectReference:nil];
    if (_current && _current->image && !groupPart.empty() && !matchGroup(_group)) {
        for (const auto& g : _current->image->channelGroups()) {
            if (matchGroup(g.name)) { [self selectChannelGroup:ns(g.name)]; break; }
        }
    }
}

- (NSArray<LCRow*>*)visibleRows { if (_rowsDirty) [self rowsChanged]; return _rows ?: @[]; }

- (NSInteger)rowIndexOfImage:(LCImage*)image {
    if (!image || !image->visible) return NSNotFound;
    NSInteger row = 0;
    for (LCRow* r in self.visibleRows) {
        if (r.image == image) return row;
        ++row;
    }
    return NSNotFound;
}

- (void)insertImage:(LCImage*)image at:(size_t)index { _images.insert(_images.begin() + (ptrdiff_t)min(index, _images.size()), image); }

- (void)dropImage:(LCImage*)image {
    const auto it = ranges::find(_images, image);
    if (it == _images.end()) return;
    image->closed = true;
    _images.erase(it);
    _foldersStale = true;
    [_textures remove:image];
    [self dropUpdates:image];
    erase(_requested, image);
    if (_previous == image) _previous = nil;
    // Freeing a decoded image unmaps hundreds of megabytes: not on the main thread.
    if (auto pixels = std::move(image->image)) dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{ (void)pixels.get(); });
}

- (void)moveImage:(LCImage*)image toRow:(NSInteger)row {
    if (_rowsDirty) [self rowsChanged];
    if (row < 0 || row >= (NSInteger)_rows.count || !image || image->closed) return;
    LCImage* target = _rows[(NSUInteger)row].image;
    if (target == image) return;
    const auto from = ranges::find(_images, image), to = ranges::find(_images, target);
    if (from == _images.end() || to == _images.end()) return;
    if (from < to) rotate(from, from + 1, to + 1);
    else rotate(to, from, from + 1);
    [self rowsChanged];
}

- (void)renameImage:(LCImage*)image caption:(NSString*)caption {
    if (!image || image->closed || caption.length == 0) return;
    image->title = str(caption);
    image->renamed = true;
    [self rowsChanged];
}

- (void)closeImage:(LCImage*)image {
    if (!image || image->closed || ranges::find(_images, image) == _images.end()) return;
    // The image after it takes over; at the end of the list the one before it.
    LCImage* next = [self neighbourOf:image forward:YES];
    if (next && ranges::find(_images, next) < ranges::find(_images, image)) next = [self neighbourOf:image forward:NO];
    if (next == image) next = nil;

    const bool wasSelected = [self anchor] == image, wasCurrent = _current == image, wasReference = _reference == image || _pendingReference == image;
    if (_pending == image) _pending = nil;
    if (_pendingReference == image) _pendingReference = nil;
    if (wasCurrent) _current = nil;
    if (wasReference) _reference = nil;
    [self dropImage:image];
    if (wasSelected && !next) _unselected = true; // others may be hidden by the search
    [self rowsChanged];
    if (wasCurrent || wasReference) [self changed:LCChangeSelection | LCChangeStatistics | LCChangeTexture]; // also when no other image can take its place
    if (_images.empty()) {
        _unselected = false;
        [self selectImage:nil];
        [self selectReference:nil];
        return;
    }
    if (wasSelected || wasCurrent) [self choose:_pending ?: next keepPlaying:NO];
    if (wasReference) [self selectReference:next];
}

- (NSArray<LCImage*>*)listedImages {
    if (_rowsDirty) [self rowsChanged];
    NSMutableArray* list = [NSMutableArray array];
    for (LCImage* i : _images) if (i->visible || i->behind) [list addObject:i];
    return list;
}
- (void)closeAllVisibleImages {
    NSArray<LCImage*>* closing = self.listedImages;
    if (closing.count == 0) return;
    _current = _reference = _pending = _pendingReference = nil;
    _hiddenByFilter = nil;
    _unselected = true;
    for (LCImage* i in closing) [self dropImage:i];
    if (_images.empty()) _unselected = false;
    [self rowsChanged];
    if (![self anchor]) [self selectImage:nil];
    [self selectReference:nil];
    [self changed:LCChangeSelection | LCChangeStatistics | LCChangeTexture];
}

- (NSString*)filter { return ns(_filter); }
- (void)setFilter:(NSString*)filter { _filter = str(filter); [self rowsChanged]; }
- (BOOL)filterIsRegex { return _regex; }
- (void)setFilterIsRegex:(BOOL)value { _regex = value; [self rowsChanged]; [self changed:LCChangeSettings]; }

// ---- selection ----

- (LCImage*)currentImage { return _current; }
- (LCImage*)referenceImage { return _reference; }
- (LCImage*)pendingImage { return _pending; }
- (LCImage*)pendingReference { return _pendingReference; }

- (void)selectImage:(LCImage*)image { [self choose:image keepPlaying:NO]; }

- (void)choose:(LCImage*)image keepPlaying:(BOOL)keepPlaying {
    if (!keepPlaying && _playing) self.playing = NO;
    _keepPlaying = keepPlaying;
    if (!image) {
        if (_current || _pending) [self changed:LCChangeSelection | LCChangeStatistics | LCChangeTexture];
        _current = _pending = nil;
        _wantedGroup.clear();
        [self setNeedsPump];
        return;
    }
    if (image->closed || !image->visible) return;
    _unselected = false;
    _hiddenByFilter = nil;
    if (!keepPlaying) image->unreadable = false; // an explicit choice tries again; playback passes by
    if (LCImage* from = [self anchor]; from && from != image) {
        const auto a = ranges::find(_images, from), b = ranges::find(_images, image);
        _forward = b >= a;
    }
    _pending = image;
    [self settle];
    if (_pending) [self changed:LCChangeSelection]; // still being read: the title says so
    if (_pending && !_collapsed.empty()) [self rowsChanged];
    [self setNeedsPump];
}

- (void)selectReference:(LCImage*)image {
    if (!image) {
        if (_reference || _pendingReference) [self changed:LCChangeSelection | LCChangeStatistics | LCChangeTexture];
        _reference = _pendingReference = nil;
        return;
    }
    if (image->closed) return;
    image->unreadable = false;
    _pendingReference = image;
    [self settle];
    [self setNeedsPump];
}

// Everything on screen changes in one step, and only when it can be drawn at once. Until then the old picture stays.
- (void)settle {
    LCImage* image = _pending ?: _current;
    LCImage* reference = _pendingReference ?: _reference;
    if (!_pending && !_pendingReference && _wantedGroup.empty()) return;
    if (_pending && !(image->image && image->image->pixelsResident())) { [self setNeedsPump]; return; }

    // The reference uses the channel names of the image it is compared with.
    const string group = image && image->image ? [self groupFor:image] : "";
    vector<string> channels;
    if (image && image->image) for (const auto& c : image->image->channelsInGroup(group)) channels.push_back(c);
    const auto ready = [&](LCImage* i) {
        if (!i || channels.empty() || !i->image || !canHaveTexture(*i->image)) return true;
        if (!i->image->pixelsResident()) return false;
        if ([_textures readyTextureFor:i channels:channels]) return true;
        if ([_textures failedFor:i channels:channels]) return true; // reported; shown without a picture instead of waiting forever
        [_textures prepare:i channels:channels urgent:YES];
        return false;
    };

    const bool referenceDecoded = !_pendingReference || (reference->image && reference->image->pixelsResident());
    if (!referenceDecoded) [self setNeedsPump];
    // An undecoded new reference does not hold up the selection.
    LCImage* shownReference = referenceDecoded ? reference : _reference;
    const bool imageReady = ready(image), referenceReady = ready(shownReference);
    if (!imageReady || !referenceReady) return;

    if (_pending) {
        if (_current != image) _previous = _current;
        _current = image;
        _pending = nil;
        image->lastShown = ++_tick;
        if (image->image && !canHaveTexture(*image->image)) {
            [self report:fmt::format("{} is too large to show ({}x{}).", image->title, image->image->size().x(), image->image->size().y())];
        }
    }
    if (_pendingReference && referenceDecoded) {
        _reference = reference;
        _pendingReference = nil;
        reference->lastShown = ++_tick;
    }
    if (_current) _group = group;
    _wantedGroup.clear();
    if (!_collapsed.empty()) [self rowsChanged];
    [self changed:LCChangeSelection | LCChangeTexture | LCChangeStatistics];
    [self enforceBudget];
    [self setNeedsPump];
}

- (LCImage*)neighbourOf:(LCImage*)image forward:(BOOL)forward {
    const auto n = (ptrdiff_t)_images.size();
    if (n == 0) return nil;
    const auto it = ranges::find(_images, image);
    const ptrdiff_t start = it == _images.end() ? 0 : it - _images.begin();
    ptrdiff_t id = start;
    do id = (id + n + (forward ? 1 : -1)) % n; while (!_images[(size_t)id]->visible && id != start);
    return _images[(size_t)id];
}

- (void)selectNext:(BOOL)forward { [self choose:[self neighbourOf:[self anchor] forward:forward] keepPlaying:NO]; }
- (void)advancePlayback {
    if (_pending) return;
    LCImage* next = [self neighbourOf:_current forward:YES];
    while (next != _current && next->unreadable && !next.pixelsResident) next = [self neighbourOf:next forward:YES]; // a lost frame does not stop the film
    [self choose:next keepPlaying:YES];
}
- (void)selectNextReference:(BOOL)forward { [self selectReference:[self neighbourOf:_pendingReference ?: _reference forward:forward]]; }
- (LCImage*)visibleImageAt:(NSInteger)index { NSArray<LCRow*>* rows = self.visibleRows; return rows.count == 0 ? nil : rows[(NSUInteger)clamp<NSInteger>(index, 0, (NSInteger)rows.count - 1)].image; }

// ---- channel groups ----

- (NSString*)currentChannelGroup { return ns(_group); }

- (NSArray<NSString*>*)visibleChannelGroups {
    NSMutableArray* list = [NSMutableArray array];
    if (!_current || !_current->image) return list;
    const auto parts = splitFilter(_filter);
    const Matcher match{parts.second, _regex};
    for (const auto& g : _current->image->channelGroups()) if (match(g.name)) [list addObject:ns(g.name)];
    return list;
}

- (void)selectChannelGroup:(NSString*)group {
    if (!_current || !_current->image) return;
    _wantedGroup = str(group);
    _wantedGroup = [self groupFor:_current];
    [self settle];
}

- (void)selectNextChannelGroup:(BOOL)forward {
    NSArray<NSString*>* groups = self.visibleChannelGroups;
    if (groups.count == 0) return;
    const NSUInteger at = [groups indexOfObject:ns(_wantedGroup.empty() ? _group : _wantedGroup)];
    const NSUInteger next = at == NSNotFound ? 0 : (at + (forward ? 1 : groups.count - 1)) % groups.count;
    [self selectChannelGroup:groups[next]];
}

- (void)ungroupCurrentChannelGroup {
    if (_current && _current->image) _current->image->ungroup(_group);
    if (_reference && _reference->image) _reference->image->ungroup(_group);
    if (!_current) return;
    _wantedGroup = [self groupFor:_current]; // the first of the new single-channel groups when the old one is gone
    [self settle];
    [self changed:LCChangeSelection];
}

// ---- similar-image groups ----

- (void)groupSimilarImages {
    if (_images.empty()) return;
    if (_images.size() > MAX_GROUPED_IMAGES) {
        [self report:fmt::format("Not grouping: {} images are open, the limit is {}. Close some images first.", _images.size(), MAX_GROUPED_IMAGES)];
        return;
    }
    [self startSweep]; // calls applyGroups when every image has a signature
}

- (void)applyGroups {
    if (_images.empty()) return;
    vector<ImageSignature> signatures;
    signatures.reserve(_images.size());
    for (LCImage* i : _images) signatures.push_back(i->signature);
    const auto cluster = groupSimilar(signatures);

    const size_t count = ranges::max(cluster) + 1;
    vector<size_t> size(count, 0), first(count, SIZE_MAX), id(count, 0);
    for (size_t i = 0; i < cluster.size(); ++i) {
        ++size[cluster[i]];
        first[cluster[i]] = min(first[cluster[i]], i);
    }
    // Ids 1, 2, ... for groups of two or more, in list order. Single images keep 0.
    size_t groups = 0;
    for (size_t c = 0; c < count; ++c) if (size[c] >= 2) id[c] = ++groups;

    // Members move next to each other, the order stays otherwise.
    vector<size_t> order(_images.size());
    iota(order.begin(), order.end(), 0);
    ranges::stable_sort(order, [&](size_t a, size_t b) { return first[cluster[a]] < first[cluster[b]]; });
    vector<LCImage*> sorted;
    for (const size_t i : order) {
        _images[i]->group = id[cluster[i]];
        sorted.push_back(_images[i]);
    }
    _images = std::move(sorted);
    _groupFilter = 0;
    _collapsed.clear();
    [self rowsChanged];
    [self changed:LCChangeSettings];
}

- (void)toggleGroupCollapsed:(NSUInteger)group {
    if (group == 0) return;
    if (!_collapsed.erase(group)) _collapsed.insert(group);
    [self rowsChanged];
    [self changed:LCChangeSettings];
}

- (BOOL)allGroupsCollapsed { return !_collapsed.empty(); }
- (void)setAllGroupsCollapsed:(BOOL)collapsed {
    _collapsed.clear();
    if (collapsed) for (LCImage* i : _images) if (i->group != 0) _collapsed.insert(i->group);
    [self rowsChanged];
    [self changed:LCChangeSettings];
}

- (BOOL)groupFilterEnabled { return _groupFilter != 0; }
- (void)setGroupFilterEnabled:(BOOL)enabled {
    LCImage* image = [self anchor];
    _groupFilter = enabled && image ? image->group : 0;
    [self rowsChanged];
    [self changed:LCChangeSettings];
}

- (void)selectNeighborGroup:(BOOL)forward {
    const auto it = ranges::find(_images, [self anchor]);
    if (it == _images.end()) return;
    const size_t n = _images.size(), start = (size_t)(it - _images.begin());
    const auto same = [&](size_t a, size_t b) { return _images[a]->group != 0 && _images[a]->group == _images[b]->group; };
    // The first member that can be shown. With the group filter on, the filter moves along, so hidden members count too.
    const auto landing = [&](size_t k) -> LCImage* {
        if (_images[k]->group == 0) return _groupFilter != 0 || _images[k]->visible ? _images[k] : nil;
        for (LCImage* i : _images) if (i->group == _images[k]->group && (_groupFilter != 0 || i->visible)) return i;
        return nil;
    };
    LCImage* target = nil;
    size_t i = start;
    for (size_t step = 1; step < n && !target; ++step) {
        i = forward ? (i + 1) % n : (i + n - 1) % n;
        if (!same(i, start)) target = landing(i);
    }
    if (!target) return;
    if (_groupFilter != 0) {
        _groupFilter = target->group;
        _pending = target; // so that the filter below does not move the selection to the first row
        [self rowsChanged];
        [self changed:LCChangeSettings];
    }
    [self choose:target keepPlaying:NO];
}
@end
