// GPU textures: level 0 holds the same values as tev::Image::texture() uploaded, always with a full mipmap chain. The work runs on a worker
// thread and a command queue of its own, so drawing never waits for an upload.
#import "SessionInternal.h"
#include <tev/Common.h>
#include <malloc/malloc.h>

using namespace tev;
using namespace std;

static const char* KERNEL = R"(
#include <metal_stdlib>
using namespace metal;
kernel void expandHalf(device const half* src [[buffer(0)]], texture2d<float, access::write> dst [[texture(0)]], uint2 p [[thread_position_in_grid]]) {
    const ulong i = 3 * ((ulong)p.y * dst.get_width() + p.x);
    dst.write(float4(src[i], src[i + 1], src[i + 2], 1.0f), p);
}
kernel void expandFloat(device const float* src [[buffer(0)]], texture2d<float, access::write> dst [[texture(0)]], uint2 p [[thread_position_in_grid]]) {
    const ulong i = 3 * ((ulong)p.y * dst.get_width() + p.x);
    dst.write(float4(src[i], src[i + 1], src[i + 2], 1.0f), p);
})";

bool canHaveTexture(const Image& image) { return image.size().x() <= maxTextureSize() && image.size().y() <= maxTextureSize(); }

namespace {
struct Slot {
    LCImage* image;
    vector<string> channels;
    LCTexture* texture; // nil until ready
    bool preparing = false, dirty = false, failed = false;
    uint64_t used = 0;
    size_t bytes = 0;
    shared_ptr<int> wanted; // gone with the slot: an upload that has not begun is skipped
};
struct Source { shared_ptr<PixelBuffer> buffer; size_t offset = 0, stride = 0; bool alpha = false; };
struct Work { vector<Source> channels; int width = 0, height = 0; bool f32 = false; shared_ptr<void> pin; };
}

static string keyOf(LCImage* image, const vector<string>& channels) { return fmt::format("{}|{}", (const void*)(__bridge void*)image, join(channels, ",")); }

template <typename T> static void gather(const Work& w, T* out) {
    const size_t n = w.channels.size(), pixels = (size_t)w.width * w.height;
    for (size_t c = 0; c < n; ++c) {
        const auto& s = w.channels[c];
        if (!s.buffer) {
            for (size_t i = 0; i < pixels; ++i) out[i * n + c] = (T)(s.alpha ? 1.0f : 0.0f);
            continue;
        }
        const auto copy = [&]<typename S>(const S* data) {
            const ChannelView<const S> view{data, s.stride, s.offset, {w.width, w.height}};
            for (size_t i = 0; i < pixels; ++i) out[i * n + c] = (T)view[i];
        };
        switch (s.buffer->format()) {
            case EPixelFormat::U8: copy(s.buffer->data<uint8_t>()); break;
            case EPixelFormat::U16: copy(s.buffer->data<uint16_t>()); break;
            case EPixelFormat::U32: copy(s.buffer->data<uint32_t>()); break;
            case EPixelFormat::I8: copy(s.buffer->data<int8_t>()); break;
            case EPixelFormat::I16: copy(s.buffer->data<int16_t>()); break;
            case EPixelFormat::I32: copy(s.buffer->data<int32_t>()); break;
            case EPixelFormat::F16: copy(s.buffer->data<half>()); break;
            case EPixelFormat::F32: copy(s.buffer->data<float>()); break;
        }
    }
}

@implementation LCTextureStore {
    id<MTLDevice> _device;
    id<MTLCommandQueue> _queue;
    id<MTLComputePipelineState> _expandHalf, _expandFloat;
    dispatch_queue_t _worker;
    map<string, Slot> _slots;
    uint64_t _clock;
}

- (instancetype)initWithDevice:(id<MTLDevice>)device {
    if ((self = [super init])) {
        _device = device;
        _queue = [device newCommandQueue];
        _queue.label = @"Lucent textures";
        _worker = dispatch_queue_create("lucent.textures", dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_UTILITY, 0));
        NSError* error = nil;
        id<MTLLibrary> library = [device newLibraryWithSource:@(KERNEL) options:nil error:&error];
        if (library) {
            _expandHalf = [device newComputePipelineStateWithFunction:[library newFunctionWithName:@"expandHalf"] error:&error];
            _expandFloat = [device newComputePipelineStateWithFunction:[library newFunctionWithName:@"expandFloat"] error:&error];
        }
        if (!_expandHalf || !_expandFloat) tlog::error("Metal: {}", str(error.localizedDescription));
    }
    return self;
}

- (LCTexture*)readyTextureFor:(LCImage*)image channels:(const vector<string>&)channels {
    const auto it = _slots.find(keyOf(image, channels));
    if (it == _slots.end()) return nil;
    it->second.used = ++_clock;
    return it->second.texture;
}

- (BOOL)failedFor:(LCImage*)image channels:(const vector<string>&)channels {
    const auto it = _slots.find(keyOf(image, channels));
    return it != _slots.end() && it->second.failed;
}

- (NSUInteger)bytes {
    size_t total = 0;
    for (const auto& [key, slot] : _slots) total += slot.bytes;
    return total;
}

- (void)remove:(LCImage*)image { erase_if(_slots, [&](const auto& kv) { return kv.second.image == image; }); }
- (void)keepOnly:(const unordered_set<const void*>&)images {
    erase_if(_slots, [&](const auto& kv) { return !images.contains((__bridge void*)kv.second.image); });
    // An image with many channel groups must not collect a texture for each group ever shown: the two latest are enough to flip.
    map<const void*, vector<uint64_t>> uses;
    for (const auto& [key, slot] : _slots) uses[(__bridge void*)slot.image].push_back(slot.used);
    for (auto& [image, list] : uses) ranges::sort(list, greater{});
    erase_if(_slots, [&](const auto& kv) {
        const auto& list = uses[(__bridge void*)kv.second.image];
        return list.size() > 2 && !kv.second.preparing && kv.second.used < list[1];
    });
}

- (void)contentChanged:(LCImage*)image {
    vector<vector<string>> again;
    for (auto& [key, slot] : _slots) {
        if (slot.image != image) continue;
        slot.dirty = true;
        slot.failed = false; // other pixels: worth another try
        if (!slot.preparing) again.push_back(slot.channels);
    }
    for (const auto& channels : again) [self prepare:image channels:channels urgent:YES];
}

- (void)prepare:(LCImage*)image channels:(const vector<string>&)channels urgent:(BOOL)urgent {
    if (channels.empty() || channels.size() > 4 || !image->image || !image->image->pixelsResident() || !canHaveTexture(*image->image)) return;
    const string key = keyOf(image, channels);
    auto& slot = _slots[key];
    if (slot.preparing || slot.failed || (slot.texture && !slot.dirty)) return;
    slot.used = ++_clock;
    slot.image = image;
    slot.channels = channels;
    slot.preparing = true;
    slot.wanted = make_shared<int>(0);
    const weak_ptr<int> wanted = slot.wanted;
    slot.dirty = false;

    auto work = make_shared<Work>();
    work->width = image->image->size().x();
    work->height = image->image->size().y();
    work->pin = image->image->pinPixels(); // eviction must not free the pixels while they are read
    for (const auto& name : channels) {
        Source s{.alpha = &name == &channels[min<size_t>(3, channels.size() - 1)] && channels.size() == 4};
        if (const Channel* c = image->image->channel(name)) {
            s = {c->dataBuf(), c->offset(), c->stride(), false};
            work->f32 |= c->desiredPixelFormat() == EPixelFormat::F32;
        } else {
            s.alpha |= Channel::isAlpha(name);
        }
        work->channels.push_back(s);
    }

    const LCChannelLayout layout = [&] {
        const bool alpha = channels.size() > 1 && Channel::isAlpha(channels.back());
        switch (channels.size()) {
            case 1: return LCChannelLayoutR;
            case 2: return alpha ? LCChannelLayoutRA : LCChannelLayoutRG;
            case 3: return alpha ? LCChannelLayoutRGA : LCChannelLayoutRGB;
            default: return LCChannelLayoutRGBA;
        }
    }();

    __weak LCTextureStore* weak = self;
    dispatch_block_t block = dispatch_block_create_with_qos_class(DISPATCH_BLOCK_ENFORCE_QOS_CLASS, urgent ? QOS_CLASS_USER_INITIATED : QOS_CLASS_UTILITY, 0, ^{
        if (wanted.expired()) { work->pin.reset(); return; } // closed, or passed by while flipping through the list
        [weak upload:work layout:layout done:^(LCTexture* texture, size_t bytes) {
            work->pin.reset();
            onMain([weak, key, image, texture, bytes] { [weak finished:key image:image texture:texture bytes:bytes]; });
        }];
    });
    dispatch_async(_worker, block);
}

- (void)finished:(const string&)key image:(LCImage*)image texture:(LCTexture*)texture bytes:(size_t)bytes {
    const auto it = _slots.find(key);
    if (it == _slots.end() || it->second.image != image) return; // closed or no longer kept
    it->second.preparing = false;
    it->second.failed = !texture && !it->second.dirty; // newer pixels wait: they get their own try
    if (texture) {
        it->second.texture = texture;
        it->second.bytes = bytes;
    } else { // what it held belongs to pixels that are gone
        it->second.texture = nil;
        it->second.bytes = 0;
    }
    if (it->second.dirty) {
        const auto channels = it->second.channels;
        [self prepare:image channels:channels urgent:YES];
    }
    if (self.onReady) self.onReady(image);
}

// Worker thread.
- (void)upload:(shared_ptr<Work>)w layout:(LCChannelLayout)layout done:(void (^)(LCTexture*, size_t))done {
    @autoreleasepool {
        const size_t n = w->channels.size(), component = w->f32 ? 4 : 2, length = (size_t)w->width * w->height * n * component;
        const auto format = w->f32 ? EPixelFormat::F32 : EPixelFormat::F16;
        bool direct = true;
        for (size_t c = 0; c < n; ++c) {
            const auto& s = w->channels[c];
            direct &= s.buffer && s.buffer == w->channels[0].buffer && s.stride == n && s.offset == c && s.buffer->format() == format;
        }

        id<MTLBuffer> buffer = nil;
        auto keep = make_shared<shared_ptr<PixelBuffer>>(direct ? w->channels[0].buffer : nullptr);
        if (direct) {
            void* data = (*keep)->dataBytes();
            const size_t page = getpagesize(), rounded = (length + page - 1) / page * page;
            if ((uintptr_t)data % page == 0 && malloc_size(data) >= rounded) {
                buffer = [_device newBufferWithBytesNoCopy:data length:rounded options:MTLResourceStorageModeShared deallocator:nil];
            }
            if (!buffer) buffer = [_device newBufferWithBytes:data length:length options:MTLResourceStorageModeShared];
        } else {
            buffer = [_device newBufferWithLength:length options:MTLResourceStorageModeShared];
            if (buffer) w->f32 ? gather(*w, (float*)buffer.contents) : gather(*w, (half*)buffer.contents);
        }

        const MTLPixelFormat formats[2][3] = {{MTLPixelFormatR16Float, MTLPixelFormatRG16Float, MTLPixelFormatRGBA16Float}, {MTLPixelFormatR32Float, MTLPixelFormatRG32Float, MTLPixelFormatRGBA32Float}};
        auto* descriptor = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:formats[w->f32][n == 1 ? 0 : n == 2 ? 1 : 2] width:w->width height:w->height mipmapped:YES];
        descriptor.usage = MTLTextureUsageShaderRead | (n == 3 ? MTLTextureUsageShaderWrite : 0);
        descriptor.storageMode = MTLStorageModePrivate;
        id<MTLTexture> texture = [_device newTextureWithDescriptor:descriptor];
        id<MTLCommandBuffer> commands = [_queue commandBuffer];
        id<MTLComputePipelineState> pipeline = w->f32 ? _expandFloat : _expandHalf;
        if (!buffer || !texture || !commands || (n == 3 && !pipeline)) {
            tlog::error("The GPU could not take an image of {}x{} pixels.", w->width, w->height);
            done(nil, 0);
            return;
        }

        if (n == 3) {
            id<MTLComputeCommandEncoder> encoder = [commands computeCommandEncoder];
            [encoder setComputePipelineState:pipeline];
            [encoder setBuffer:buffer offset:0 atIndex:0];
            [encoder setTexture:texture atIndex:0];
            const NSUInteger tw = pipeline.threadExecutionWidth;
            [encoder dispatchThreads:MTLSizeMake(w->width, w->height, 1) threadsPerThreadgroup:MTLSizeMake(tw, pipeline.maxTotalThreadsPerThreadgroup / tw, 1)];
            [encoder endEncoding];
        }
        id<MTLBlitCommandEncoder> blit = [commands blitCommandEncoder];
        if (n != 3) {
            [blit copyFromBuffer:buffer sourceOffset:0 sourceBytesPerRow:(size_t)w->width * n * component sourceBytesPerImage:length
                      sourceSize:MTLSizeMake(w->width, w->height, 1) toTexture:texture destinationSlice:0 destinationLevel:0 destinationOrigin:MTLOriginMake(0, 0, 0)];
        }
        if (texture.mipmapLevelCount > 1) [blit generateMipmapsForTexture:texture];
        [blit endEncoding];
        const CGSize size = CGSizeMake(w->width, w->height);
        [commands addCompletedHandler:^(id<MTLCommandBuffer> finished) {
            keep->reset(); // the GPU has read the pixels
            if (finished.error) tlog::error("Texture upload failed: {}", str(finished.error.localizedDescription));
            done(finished.error ? nil : [[LCTexture alloc] initWithTexture:texture layout:layout size:size], texture.allocatedSize);
        }];
        [commands commit];
    }
}
@end
