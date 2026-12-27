// Where does a RAW decode spend its time, and how fast is a preview? Usage: raw-stages <file.arw...>
#include <libraw/libraw.h>
#import <Foundation/Foundation.h>
#import <ImageIO/ImageIO.h>
#include <chrono>
#include <cstdio>
#include <vector>
#include <algorithm>
#include <string>
using Clock = std::chrono::steady_clock;
static double since(Clock::time_point a) { return std::chrono::duration<double, std::milli>(Clock::now() - a).count(); }
static double med(std::vector<double> v) { std::sort(v.begin(), v.end()); return v[v.size() / 2]; }
struct P { Clock::time_point last; int prev = -1; std::vector<std::pair<int, double>> t; };
static int cb(void* d, enum LibRaw_progress s, int, int) {
    auto* p = (P*)d; auto n = Clock::now();
    if (p->prev >= 0) { double e = std::chrono::duration<double, std::milli>(n - p->last).count(); if (!p->t.empty() && p->t.back().first == p->prev) p->t.back().second += e; else p->t.push_back({p->prev, e}); }
    p->prev = s; p->last = n; return 0;
}
int main(int argc, char** argv) {
    for (int a = 1; a < argc; ++a) {
        NSData* data = [NSData dataWithContentsOfFile:@(argv[a])];
        std::vector<double> op, un, full, half, th; P prog; int w = 0, h = 0, tw = 0, thh = 0;
        for (int k = 0; k < 3; ++k) {
            LibRaw r; r.imgdata.params.use_camera_matrix = 1; r.imgdata.params.use_camera_wb = 1;
            auto t = Clock::now(); r.open_buffer((void*)data.bytes, data.length); op.push_back(since(t));
            t = Clock::now(); r.unpack(); un.push_back(since(t));
            if (k == 2) { prog.last = Clock::now(); r.set_progress_handler(cb, &prog); }
            t = Clock::now(); r.dcraw_process(); full.push_back(since(t)); w = r.imgdata.sizes.iwidth; h = r.imgdata.sizes.iheight;
            LibRaw q; q.imgdata.params.use_camera_matrix = 1; q.imgdata.params.use_camera_wb = 1; q.imgdata.params.half_size = 1;
            t = Clock::now(); q.open_buffer((void*)data.bytes, data.length); q.unpack(); q.dcraw_process(); half.push_back(since(t));
            t = Clock::now();
            @autoreleasepool {
                CGImageSourceRef s = CGImageSourceCreateWithData((__bridge CFDataRef)data, nil);
                CGImageRef im = CGImageSourceCreateThumbnailAtIndex(s, 0, (__bridge CFDictionaryRef)@{(id)kCGImageSourceCreateThumbnailFromImageIfAbsent: @YES, (id)kCGImageSourceThumbnailMaxPixelSize: @2048, (id)kCGImageSourceCreateThumbnailWithTransform: @YES, (id)kCGImageSourceShouldCacheImmediately: @YES});
                if (im) { tw = (int)CGImageGetWidth(im); thh = (int)CGImageGetHeight(im); CGImageRelease(im); }
                if (s) CFRelease(s);
            }
            th.push_back(since(t));
        }
        printf("%s %dx%d\n  open %.0f  unpack %.0f  dcraw_process %.0f ms | half-size total %.0f ms | ImageIO embedded preview %dx%d %.0f ms\n", strrchr(argv[a], '/') + 1, w, h, med(op), med(un), med(full), med(half), tw, thh, med(th));
        for (auto& [s, e] : prog.t) if (e > 3) printf("    %-24s %6.0f ms\n", libraw_strprogress((LibRaw_progress)s), e);
        fflush(stdout);
    }
}
