// Lucent native: histogram and image signature, moved unchanged out of ../src/ImageCanvas.cpp, ImageViewer.cpp and ImageViewerMemory.cpp. GPLv3.
#pragma once
#include <tev/Image.h>

namespace lucent {

struct Statistics {
    float mean, maximum, minimum;
    std::vector<float> histogram;
    std::vector<nanogui::Color> histogramColors;
    int nChannels = 0;
    int histogramZero = 0;
};

tev::Task<std::shared_ptr<Statistics>> computeStatistics(
    std::shared_ptr<tev::Image> image, std::shared_ptr<tev::Image> reference, std::string_view requestedChannelGroup, tev::EMetric metric, tev::Box2i region,
    const tev::chroma_t& chroma, tev::ituth273::ETransfer transfer, bool adaptWhitePoint, bool premultipliedAlpha, int priority
);

} // namespace lucent

namespace tev {
ImageSignature computeSignature(const Image& image);
uint64_t pixelSampleHash(const Image& image);
}
