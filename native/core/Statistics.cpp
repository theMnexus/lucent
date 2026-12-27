// Lucent native: moved unchanged out of ../src/ImageCanvas.cpp, ImageViewer.cpp and ImageViewerMemory.cpp (tev, Copyright (C) 2025 Thomas Müller). GPLv3.
#include "Statistics.h"

#include <tev/Colors.h>
#include <tev/Common.h>
#include <tev/Simd.h>
#include <tev/ThreadPool.h>

#include <chrono>
#include <cstring>
#include <functional>

using namespace nanogui;
using namespace std;
using namespace tev;

Task<shared_ptr<lucent::Statistics>> lucent::computeStatistics(
    shared_ptr<Image> image,
    shared_ptr<Image> reference,
    string_view requestedChannelGroup,
    EMetric metric,
    Box2i region,
    const chroma_t& chroma,
    ituth273::ETransfer transfer,
    bool adaptWhitePoint,
    bool premultipliedAlpha,
    int priority
) {
    TEV_ASSERT(image, "Image must be valid.");

    // If the crop region is outside the image, intersect. If no intersection, use the empty region about the origin.
    region = region.intersect(Box2i{image->size()});
    if (!region.isValid()) {
        region = Box2i{0};
    }

    const auto start = chrono::steady_clock::now();
    const auto scopeGuard = ScopeGuard([&]() {
        const auto end = chrono::steady_clock::now();
        const chrono::duration<double> elapsedSeconds = end - start;
        tlog::debug("Computed canvas statistics for {} in {:.4f} seconds.", image->name(), elapsedSeconds.count());
    });

    auto flattened = co_await image->getHdrImageData(reference, requestedChannelGroup, metric, priority);
    const auto views = flattened | views::transform([](Channel& c) { return c.view<float>(); }) | toVector;

    const ChannelView<float>* alphaChannel = nullptr;

    // Only treat the alpha channel specially if it is not the only channel of the image.
    if (ranges::any_of(flattened, [](const Channel& c) { return !c.isAlpha(); })) {
        if (flattened.back().isAlpha()) {
            alphaChannel = &views.back();
        }
    }

    const auto result = make_shared<lucent::Statistics>();
    const auto nColorChannels = alphaChannel ? (flattened.size() - 1) : flattened.size();
    result->nChannels = (int)nColorChannels;

    result->histogramColors.resize(nColorChannels);
    for (size_t i = 0; i < nColorChannels; ++i) {
        string rgba[] = {"R", "G", "B", "A"};
        string colorName = nColorChannels == 1 ? "L" : rgba[std::min(i, 3uz)];
        result->histogramColors[i] = Channel::color(colorName, false);
    }

    const auto regionSize = region.size();
    const auto numPixels = region.area();
    const auto numSamples = nColorChannels * numPixels;

    // If we have 3 color channels, apply alpha, the inspection chroma, and transfer function
    if (nColorChannels >= 3) {
        const auto mat = convertColorspaceMatrix(
            rec709Chroma(), chroma, adaptWhitePoint ? ERenderingIntent::RelativeColorimetric : ERenderingIntent::AbsoluteColorimetric
        );

        const auto mview = MultiChannelView<float>{views};
        co_await ThreadPool::global().parallelFor(
            region.min.y(),
            region.max.y(),
            numSamples,
            [&](int y) {
                simdFor(region.min.x(), region.max.x(), [&]<class B>(int x) {
                    const auto alpha = alphaChannel && !premultipliedAlpha ? loadChannel<B>(*alphaChannel, x, y) : B{1.0f};
                    const auto alphaFactor = xsimd::select(alpha == B{0.0f}, B{0.0f}, 1.0f / alpha);

                    auto rgb = loadChannels<B, 3>(mview, x, y) * alphaFactor;
                    for (size_t c = 0; c < 3; ++c) {
                        rgb[c] *= alphaFactor;
                    }

                    rgb = ituth273::transferRgb(transfer, simdMatmul(mat, rgb));
                    storeChannels<B>(rgb, mview, x, y);
                });
            },
            priority
        );
    } else {
        // Otherwise, apply just alpha and transfer function
        if (transfer != ituth273::ETransfer::Linear || (alphaChannel && !premultipliedAlpha)) {
            co_await ThreadPool::global().parallelFor(
                region.min.y(),
                region.max.y(),
                numSamples,
                [&](int y) {
                    simdFor(region.min.x(), region.max.x(), [&]<class B>(int x) {
                        const auto alpha = alphaChannel && !premultipliedAlpha ? loadChannel<B>(*alphaChannel, x, y) : B{1.0f};
                        const auto alphaFactor = xsimd::select(alpha == B{0.0f}, B{0.0f}, 1.0f / alpha);

                        for (size_t c = 0; c < nColorChannels; ++c) {
                            const auto val = loadChannel<B>(views[c], x, y) * alphaFactor;
                            storeChannel<B>(views[c], x, y, ituth273::transferComponent(transfer, val));
                        }
                    });
                },
                priority
            );
        }
    }

    struct Stats {
        double mean = 0;
        float maximum = -numeric_limits<float>::infinity();
        float minimum = numeric_limits<float>::infinity();
    } stats;

    // Parallel stats computation: every task computes its own stats, which are combined at the end.
    {
        vector<Stats> perLineStats(regionSize.y());

        co_await ThreadPool::global().parallelFor(
            region.min.y(),
            region.max.y(),
            numSamples,
            [&](int y) {
                Stats& lineStats = perLineStats[y - region.min.y()];
                simdFor(region.min.x(), region.max.x(), [&]<class B>(int x) {
                    for (size_t c = 0; c < nColorChannels; ++c) {
                        const auto v = loadChannel<B>(views[c], x, y);

                        lineStats.mean += sum(xsimd::select(xsimd::isfinite(v), v, B{0.0f}));
                        lineStats.maximum = std::max(
                            lineStats.maximum, tev::max(xsimd::select(xsimd::isfinite(v), v, B{-numeric_limits<float>::infinity()}))
                        );
                        lineStats.minimum = std::min(
                            lineStats.minimum, tev::min(xsimd::select(xsimd::isfinite(v), v, B{numeric_limits<float>::infinity()}))
                        );
                    }
                });
            },
            priority
        );

        for (const auto& lineStats : perLineStats) {
            stats.mean += lineStats.mean;
            stats.maximum = std::max(stats.maximum, lineStats.maximum);
            stats.minimum = std::min(stats.minimum, lineStats.minimum);
        }
    }

    result->mean = numSamples > 0 ? (float)(stats.mean / numSamples) : 0;
    result->maximum = stats.maximum;
    result->minimum = stats.minimum;

    // The more pixels we have, the finer we can make the histogram without becoming noisy
    // const size_t numBins = clamp(numPixels / 512, 16uz, 512uz);
    static constexpr size_t NUM_BINS = 400;
    result->histogram.resize(NUM_BINS * nColorChannels);

    // We're going to draw our histogram in log space.
    static constexpr float addition = 0.001f;
    static const float smallest = fastLog2(addition);

    static constexpr auto symmetricLog = [](const auto val) {
        return xsimd::select(val > 0, (fastLog2(val + addition) - smallest), -(fastLog2(-val + addition) - smallest));
    };
    static constexpr auto symmetricLogInverse = [](const auto val) {
        return xsimd::select(val > 0, (fastExp2(val + smallest) - addition), -(fastExp2(-val + smallest) - addition));
    };

    const float minLog = symmetricLog(stats.minimum);
    const float diffLog = symmetricLog(stats.maximum) - minLog;

    const auto valToBin = [minLog, diffLog]<class B>(const B& val) {
        using vi = int_companion_t<B>;
        return xsimd::clip(floatToInt(NUM_BINS * (symmetricLog(val) - B{minLog}) / B{diffLog}), vi{0}, vi(NUM_BINS - 1));
    };

    result->histogramZero = valToBin(0.0f);

    const auto binToVal = [minLog, diffLog](const float val) { return symmetricLogInverse((diffLog * val / NUM_BINS) + minLog); };

    // In the strange case that we have 0 channels, early return, because the histogram makes no sense.
    if (nColorChannels == 0) {
        co_return result;
    }

    // Parallel histogram computation: every task computes its own histogram, which are combined at the end.
    {
        const size_t approxCost = numSamples *
            8; // constant factor to represent the increased workload of log/exp and somewhat random memory writes
        const size_t numTasks = nextMultiple(ThreadPool::global().nTasks<size_t>(0, numPixels, approxCost), nColorChannels);
        const size_t numTasksPerChannel = numTasks / nColorChannels;

        vector<float> perTaskHistograms(NUM_BINS * nColorChannels * numTasks);

        co_await ThreadPool::global().parallelFor(
            0uz,
            numTasks,
            numeric_limits<uint32_t>::max(), // Maximum parallelism up to numTasks threads
            [&](size_t i) {
                const size_t c = i % nColorChannels;
                const size_t taskPerChannelIndex = i / nColorChannels;

                const int taskStart = region.size().y() * taskPerChannelIndex / numTasksPerChannel + region.min.y();
                const int taskEnd =
                    std::min((int)(region.size().y() * (taskPerChannelIndex + 1) / numTasksPerChannel) + region.min.y(), region.max.y());

                float* const histogram = perTaskHistograms.data() + NUM_BINS * i;
                const auto& channel = views[c];

                for (int y = taskStart; y < taskEnd; ++y) {
                    simdFor(region.min.x(), region.max.x(), [&]<class B>(int x) {
                        const auto bin = valToBin(loadChannel<B>(channel, x, y));

                        if constexpr (is_same_v<B, float>) {
                            histogram[bin] += alphaChannel ? (*alphaChannel)[x, y] : 1;
                        } else {
                            alignas(B::arch_type::alignment()) int32_t binArray[B::size];
                            bin.store_aligned(binArray);
                            for (size_t j = 0; j < B::size; ++j) {
                                histogram[binArray[j]] += alphaChannel ? (*alphaChannel)[x + j, y] : 1;
                            }
                        }
                    });
                }
            },
            priority
        );

        co_await ThreadPool::global().parallelFor(
            0uz,
            NUM_BINS * nColorChannels,
            NUM_BINS * nColorChannels * numTasks,
            [&](size_t i) {
                const size_t stride = NUM_BINS * nColorChannels;
                for (size_t j = 0; j < numTasks; ++j) {
                    result->histogram[i] += perTaskHistograms[i + j * stride];
                }
            },
            priority
        );
    }

    for (size_t i = 0; i < nColorChannels; ++i) {
        for (size_t j = 0; j < NUM_BINS; ++j) {
            result->histogram[j + i * NUM_BINS] /= binToVal(j + 1) - binToVal(j);
        }
    }

    // Normalize the histogram according to the n-th largest element to avoid outliers dominating the histogram display.
    // - Ensure at least one element per color channel is excluded (typically a spike at zero)
    // - Additionally, scale by number of bins to make it a percentile-like normalization.
    auto tmp = result->histogram;
    const size_t idx = tmp.size() - 1 - (1 + NUM_BINS / 128) * nColorChannels;
    nth_element(tmp.data(), tmp.data() + idx, tmp.data() + tmp.size());

    const float norm = 1.0f / (std::max(tmp[idx], 0.1f) * 1.3f);
    for (size_t i = 0; i < nColorChannels; ++i) {
        for (size_t j = 0; j < NUM_BINS; ++j) {
            result->histogram[j + i * NUM_BINS] *= norm;
        }
    }

    co_return result;
}


namespace tev {

// Mean luminance of a SIGNATURE_GRID^2 grid of cells, 4x4 samples per cell, from the image's first channel group.
ImageSignature computeSignature(const Image& image) {
    ImageSignature empty;
    const auto groups = image.channelGroups();
    if (groups.empty()) {
        return empty;
    }

    vector<const Channel*> color;
    for (const auto& name : groups.front().channels) {
        if (Channel::tail(name) != "A") {
            color.push_back(image.channel(name));
        }
    }

    const auto size = image.size();
    if (color.empty() || ranges::any_of(color, [](const Channel* c) { return !c; }) || size.x() < 1 || size.y() < 1) {
        return empty;
    }

    static constexpr size_t S = 4; // samples per cell and axis
    static constexpr size_t N = SIGNATURE_GRID * S;
    vector<float> cells(SIGNATURE_GRID * SIGNATURE_GRID, 0.0f);
    for (size_t y = 0; y < N; ++y) {
        const int py = std::min((int)((y + 0.5f) * size.y() / N), size.y() - 1);
        for (size_t x = 0; x < N; ++x) {
            const int px = std::min((int)((x + 0.5f) * size.x() / N), size.x() - 1);
            const size_t idx = px + (size_t)py * size.x();
            const float lum = color.size() >= 3 ?
                0.2126f * color[0]->dynamicAt(idx) + 0.7152f * color[1]->dynamicAt(idx) + 0.0722f * color[2]->dynamicAt(idx) :
                color[0]->dynamicAt(idx);
            cells[(y / S) * SIGNATURE_GRID + x / S] += lum;
        }
    }

    auto signature = signatureFromCells(cells);

    // Capture time from EXIF, wherever the loader put it in the attribute tree.
    string dateTime, subSec;
    const function<void(span<const AttributeNode>)> find = [&](span<const AttributeNode> nodes) {
        for (const auto& node : nodes) {
            if (node.name == "DateTimeOriginal" && dateTime.empty()) {
                dateTime = node.value;
            } else if (node.name == "SubSecTimeOriginal" && subSec.empty()) {
                subSec = node.value;
            }
            find(node.children);
        }
    };
    find(image.attributes());
    signature.captureTime = parseExifTime(dateTime, subSec);
    return signature;
}

uint64_t pixelSampleHash(const Image& image) {
    uint64_t h = 1469598103934665603ull; // FNV-1a over the float bits
    const auto mix = [&](uint32_t v) {
        for (int k = 0; k < 4; ++k) {
            h = (h ^ ((v >> (8 * k)) & 0xff)) * 1099511628211ull;
        }
    };
    for (const auto& group : image.channelGroups()) {
        for (const auto& name : group.channels) {
            const Channel* c = image.channel(name);
            if (!c || !c->hasData()) {
                continue;
            }
            const size_t n = (size_t)c->size().x() * c->size().y();
            constexpr size_t SAMPLES = 65536;
            for (size_t i = 0; i < SAMPLES && n > 0; ++i) {
                const float value = c->dynamicAt(i * n / SAMPLES);
                uint32_t bits;
                memcpy(&bits, &value, sizeof(bits));
                mix(bits);
            }
        }
    }
    return h;
}

} // namespace tev
