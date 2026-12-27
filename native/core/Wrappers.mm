// Small read-only Objective-C objects handed to Swift.
#import "SessionInternal.h"
using namespace tev;

void onMain(std::function<void()> f) {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!shuttingDown()) f();
    });
}

namespace tev { // the old app defined these in main.cpp
void scheduleToMainThread(const std::function<void()>& fun) { onMain(fun); }
void redrawWindow() {}
}

@implementation LCAttribute {
    AttributeNode _node;
    NSArray<LCAttribute*>* _children;
}
- (instancetype)initWithNode:(const AttributeNode&)node {
    if ((self = [super init])) _node = node;
    return self;
}
- (NSString*)name { return ns(_node.name); }
- (NSString*)value { return ns(_node.value); }
- (NSString*)type { return ns(_node.type); }
- (NSArray<LCAttribute*>*)children {
    if (!_children) {
        NSMutableArray* list = [NSMutableArray arrayWithCapacity:_node.children.size()];
        for (const auto& c : _node.children) [list addObject:[[LCAttribute alloc] initWithNode:c]];
        _children = list;
    }
    return _children;
}
@end

@implementation LCImage
- (instancetype)initWithPath:(std::string)path selector:(std::string)sel {
    if ((self = [super init])) {
        filePath = std::move(path);
        selector = std::move(sel);
        title = [self fullName];
        visible = true;
    }
    return self;
}
- (std::string)fullName {
    if (image) return std::string{image->name()};
    return selector.empty() ? filePath : filePath + ":" + selector;
}
- (NSString*)name { return ns([self fullName]); }
- (NSString*)caption { return ns(title); }
- (NSString*)path { return ns(filePath); }
- (NSString*)details { return image ? ns(image->toString()) : ns([self fullName] + "\n\nNot read yet. Select it to load it."); }
- (BOOL)loaded { return image != nullptr; }
- (BOOL)pixelsResident { return image && image->pixelsResident(); }
- (CGSize)size { return image ? CGSizeMake(image->size().x(), image->size().y()) : CGSizeZero; }
static CGRect rect(const Box2i& b) { return CGRectMake(b.min.x(), b.min.y(), b.size().x(), b.size().y()); }
- (CGRect)dataWindow { return image ? rect(image->dataWindow()) : CGRectZero; }
- (CGRect)displayWindow { return image ? rect(image->displayWindow()) : CGRectZero; }
- (NSUInteger)version { return version; }
- (BOOL)closed { return closed; }
- (float)whiteLevel { return image ? image->whiteLevel() : DEFAULT_IMAGE_WHITE_LEVEL; }
- (NSUInteger)similarityGroup { return group; }
- (NSArray<NSString*>*)channelGroups {
    NSMutableArray* list = [NSMutableArray array];
    if (image) for (const auto& g : image->channelGroups()) [list addObject:ns(g.name)];
    return list;
}
- (NSArray<NSString*>*)channelsInGroup:(NSString*)name {
    NSMutableArray* list = [NSMutableArray array];
    if (image) for (const auto& c : image->channelsInGroup(str(name))) [list addObject:ns(c)];
    return list;
}
- (NSArray<LCAttribute*>*)attributes {
    NSMutableArray* list = [NSMutableArray array];
    if (image) for (const auto& a : image->attributes()) [list addObject:[[LCAttribute alloc] initWithNode:a]];
    return list;
}
@end

@implementation LCRow
- (instancetype)initWithImage:(LCImage*)image number:(NSUInteger)number unique:(NSRange)unique hidden:(NSUInteger)hidden head:(BOOL)head collapsed:(BOOL)collapsed {
    if ((self = [super init])) { _image = image; _number = number; _uniquePart = unique; _hiddenCount = hidden; _groupHead = head; _groupCollapsed = collapsed; }
    return self;
}
@end

@implementation LCTexture
- (instancetype)initWithTexture:(id<MTLTexture>)texture layout:(LCChannelLayout)layout size:(CGSize)size {
    if ((self = [super init])) { _texture = texture; _layout = layout; _size = size; }
    return self;
}
@end

@implementation LCStatistics
- (instancetype)initWithStatistics:(const lucent::Statistics&)s {
    if ((self = [super init])) {
        _minimum = s.minimum; _mean = s.mean; _maximum = s.maximum;
        _channelCount = s.nChannels; _binCount = s.nChannels ? (NSInteger)s.histogram.size() / s.nChannels : 0; _zeroBin = s.histogramZero;
        _histogram = [NSData dataWithBytes:s.histogram.data() length:s.histogram.size() * sizeof(float)];
        std::vector<float> rgb;
        for (const auto& c : s.histogramColors) rgb.insert(rgb.end(), {c.r(), c.g(), c.b()});
        _colors = [NSData dataWithBytes:rgb.data() length:rgb.size() * sizeof(float)];
    }
    return self;
}
@end

@implementation LCLaunchOptions
- (instancetype)init {
    if ((self = [super init])) { _windowSize = CGSizeMake(1200, 800); }
    return self;
}
- (BOOL)maximize { return _maximize; }
- (BOOL)hideUi { return _hideUi; }
- (BOOL)lowDynamicRange { return _lowDynamicRange; }
- (BOOL)resizeWindowToFit { return _resizeWindowToFit; }
- (BOOL)play { return _play; }
- (BOOL)hasWindowSize { return _hasWindowSize; }
- (CGSize)windowSize { return _windowSize; }
@end
