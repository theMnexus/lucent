// Prints SHA-256 of the full decoded 16-bit image and the median dcraw_process time.
#include <libraw/libraw.h>
#import <Foundation/Foundation.h>
#include <CommonCrypto/CommonDigest.h>
#include <chrono>
#include <algorithm>
#include <vector>
int main(int argc, char** argv) {
    const int runs = getenv("RUNS") ? atoi(getenv("RUNS")) : 3;
    for (int a = 1; a < argc; ++a) @autoreleasepool {
        NSData* d = [NSData dataWithContentsOfFile:@(argv[a])]; std::vector<double> t; unsigned char h[32]; int w = 0, hh = 0, flip = 0;
        for (int k = 0; k < runs; ++k) {
            LibRaw r; r.imgdata.params.use_camera_matrix = 1; r.imgdata.params.use_camera_wb = 1;
            if (r.open_buffer((void*)d.bytes, d.length) || r.unpack()) { printf("open failed %s\n", argv[a]); return 1; }
            auto s = std::chrono::steady_clock::now(); if (r.dcraw_process()) return 1;
            t.push_back(std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - s).count());
            w = r.imgdata.sizes.iwidth; hh = r.imgdata.sizes.iheight; flip = r.imgdata.sizes.flip;
            CC_SHA256(r.imgdata.image, (CC_LONG)((size_t)w * hh * 8), h);
        }
        std::sort(t.begin(), t.end()); char hex[65]; for (int i = 0; i < 32; ++i) sprintf(hex + 2 * i, "%02x", h[i]);
        printf("%s %dx%d flip%d %s %.0f\n", strrchr(argv[a], '/') + 1, w, hh, flip, hex, t[t.size() / 2]); fflush(stdout);
    }
}
