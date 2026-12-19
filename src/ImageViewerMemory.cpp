// Lucent: pixel memory budget, reading evicted images back on demand, and the keyboard-free benchmark (LUCENT_BENCH).
#include <tev/DecodeLimiter.h>
#include <tev/ImageButton.h>
#include <tev/ImageViewer.h>
#include <tev/PixelBudget.h>
#include <tev/ThreadPool.h>

#ifdef __APPLE__
#    include <mach/mach.h>
#endif

#include <algorithm>
#include <atomic>
#include <cstdlib>
#include <numeric>
#include <random>

using namespace nanogui;
using namespace std;

namespace tev {

namespace {

// Physical footprint as Activity Monitor and `footprint` report it, and its peak since launch. Zero where not available.
pair<size_t, size_t> physFootprint() {
#ifdef __APPLE__
    task_vm_info_data_t info;
    mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
    if (task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&info, &count) == KERN_SUCCESS) {
        return {(size_t)info.phys_footprint, (size_t)info.ledger_phys_footprint_peak};
    }
#endif
    return {0, 0};
}

constexpr size_t NEIGHBORS = 2; // kept resident (and prefetched) on each side of the current image

} // namespace

void ImageViewer::enforcePixelBudget() {
    if (mImages.empty()) {
        return;
    }

    // Protected: what is on screen, what was just shown, what is about to be shown and the list neighbors of the current image.
    unordered_set<const Image*> protectedImages = {
        mCurrentImage.get(), mCurrentReference.get(), mPendingSelection.get(), mPendingReference.get()
    };
    for (const auto& w : mRecentTextured) {
        if (auto img = w.lock()) {
            protectedImages.insert(img.get());
        }
    }

    const uint64_t round = ++*mPrefetchRound;
    const auto anchorId = imageId(selectionAnchor());
    vector<size_t> visibleIds;
    for (size_t i = 0; i < mImages.size(); ++i) {
        if (mImageButtonContainer->child_at((int)i)->visible()) {
            visibleIds.push_back(i);
        }
    }

    if (anchorId) {
        const auto pos = ranges::find(visibleIds, *anchorId);
        if (pos != visibleIds.end()) {
            const auto at = (size_t)distance(visibleIds.begin(), pos);
            for (size_t k = at >= NEIGHBORS ? at - NEIGHBORS : 0; k <= std::min(at + NEIGHBORS, visibleIds.size() - 1); ++k) {
                const auto& neighbor = mImages[visibleIds[k]];
                protectedImages.insert(neighbor.get());
                neighbor->prefetchWantedAt() = round;
                // Prefetch, so flipping through the list does not wait for the disk.
                if (!neighbor->pixelsResident()) {
                    requestPixels(neighbor, true);
                }
            }
        }
    }

    vector<PixelBudgetItem> items(mImages.size());
    size_t total = 0;
    for (size_t i = 0; i < mImages.size(); ++i) {
        const auto& image = mImages[i];
        items[i] = {
            .bytes = image->residentPixelBytes(),
            .protectedItem = protectedImages.contains(image.get()),
            .lastShown = image->lastShown(),
            .distance = anchorId ? (size_t)std::llabs((long long)i - (long long)*anchorId) : 0,
        };
        total += items[i].bytes;
    }

    size_t evicted = 0;
    for (const size_t i : evictionOrder(items, mPixelBudgetBytes)) {
        if (total <= mPixelBudgetBytes) {
            break;
        }

        if (mImages[i]->evictPixels()) {
            total -= items[i].bytes;
            ++evicted;
        }
    }

    if (evicted > 0) {
        tlog::debug("Evicted pixels of {} images. Resident: {} MB of {} MB budget.", evicted, total >> 20, mPixelBudgetBytes >> 20);
    }
}

void ImageViewer::requestPixels(const shared_ptr<Image>& image, bool prefetch) {
    if (!image || image->pixelsResident()) {
        return;
    }

    if (const auto it = mRestoring.find(image); it != mRestoring.end()) {
        if (prefetch || !it->second.prefetch) {
            return; // already on its way
        }

        // The user asked for an image that is only queued as a prefetch: make the prefetch give up and request it properly.
        image->prefetchWantedAt() = 0;
    }

    const uint64_t requestId = ++mPixelRequestCounter;
    mRestoring[image] = {requestId, prefetch};

    // Above first-time loads (negative priorities): what the user asked for first, then prefetches. Newer requests win.
    static atomic<int> sCounter{0};
    const int priority = (prefetch ? (1 << 27) : (1 << 28)) + ++sCounter;

    invokeTaskDetached(
        [this, image, priority, prefetch, requestId, round = mPrefetchRound, settings = mImagesLoader->imageLoaderSettings(),
         groupChannels = mImagesLoader->groupChannels()]() -> Task<void> {
            // Prefetches use at most 2 of the decode slots, so a click never waits behind a full row of prefetches. A queued prefetch
            // that no longer matches the current neighbors gives up before it decodes anything.
            static PrioritySemaphore sPrefetchSlots{2};
            struct PrefetchSlot {
                bool held = false;
                ~PrefetchSlot() {
                    if (held) {
                        sPrefetchSlots.release();
                    }
                }
            } prefetchSlot;

            const auto stale = [&] { return prefetch && image->prefetchWantedAt().load() < round->load(); };
            if (prefetch) {
                co_await sPrefetchSlots.acquire(priority);
                prefetchSlot.held = true;
                if (stale()) {
                    scheduleToUiThread([this, image, requestId] { dropPixelRequest(image, requestId); });
                    co_return;
                }
            }

            co_await decodeLimiter().acquire(priority);
            const DecodeSlot slot;
            if (stale()) {
                scheduleToUiThread([this, image, requestId] { dropPixelRequest(image, requestId); });
                co_return;
            }

            co_await ThreadPool::blockingIo().enqueueCoroutine(priority);
            auto result = co_await tryLoadImage(priority, image->path(), image->channelSelector(), settings, groupChannels);
            scheduleToUiThread([this, image, requestId, result = std::move(result)]() { finishPixelRestore(image, requestId, result); });
            redrawWindow();
        }
    );
}

void ImageViewer::dropPixelRequest(const shared_ptr<Image>& image, uint64_t requestId) {
    if (const auto it = mRestoring.find(image); it != mRestoring.end() && it->second.id == requestId) {
        mRestoring.erase(it);
    }

    // A skipped prefetch must not strand an image the user is waiting for.
    if (imageId(image) && !image->pixelsResident() && (mPendingSelection == image || mPendingReference == image)) {
        requestPixels(image);
    }
}

void ImageViewer::finishPixelRestore(const shared_ptr<Image>& image, uint64_t requestId, const ImageLoadResult& result) {
    if (const auto it = mRestoring.find(image); it != mRestoring.end() && it->second.id == requestId) {
        mRestoring.erase(it);
    }

    if (!imageId(image) || image->pixelsResident()) {
        return; // closed or replaced meanwhile
    }

    const auto fail = [&](string message) {
        tlog::error("{}", message);
        mImageLoadErrors.emplace_back(std::move(message));
        if (mPendingSelection == image) {
            mPendingSelection = nullptr;
        }
        if (mPendingReference == image) {
            mPendingReference = nullptr;
        }
    };

    if (!result) {
        fail(fmt::format("Could not read {} back from disk: {}", image->name(), result.error().what()));
        return;
    }

    shared_ptr<Image> fresh;
    for (const auto& candidate : *result) {
        if (candidate->name() == image->name()) {
            fresh = candidate;
        }
    }
    if (!fresh && result->size() == 1) {
        fresh = result->front();
    }
    if (!fresh) {
        fail(fmt::format("Could not read {} back from disk: the part is missing.", image->name()));
        return;
    }

    if (const auto error = image->adoptPixelsFrom(*fresh)) {
        fail(*error);
        return;
    }

    mPixelBudgetDirty = true;
    if (mPendingSelection == image) {
        selectImage(image);
    }
    if (mPendingReference == image) {
        selectReference(image);
    }

    redraw();
}

// One step = select an image, wait until its pixels are in and one frame with it was drawn, record the time. Phase 1 walks the list
// in order (the normal way to browse), phase 2 jumps to random images (worst case: most are evicted). Then log a summary and quit.
void ImageViewer::benchTick() {
    auto& b = mBench;
    redraw(); // keep frames coming while measuring

    const auto now = chrono::steady_clock::now();
    const auto ms = [](auto d) { return chrono::duration<double, milli>{d}.count(); };
    const auto residentStats = [&] {
        size_t count = 0, bytes = 0;
        for (const auto& image : mImages) {
            if (image->pixelsResident()) {
                ++count;
                bytes += image->residentPixelBytes();
            }
        }
        return pair{count, bytes};
    };

    const auto startStep = [&] {
        b.target = mImages[b.order[b.step]];
        b.targetWasResident = b.target->pixelsResident();
        b.waitedFrame = false;
        b.stepStart = chrono::steady_clock::now();
        selectImage(b.target);
    };

    if (b.phase == 0) {
        if (mImages.size() < b.expected || mImagesLoader->hasPendingLoads() || mImagesLoader->hasImageAdditions()) {
            return;
        }

        const auto [fp, peak] = physFootprint();
        const auto [count, bytes] = residentStats();
        tlog::info(
            "BENCH loaded {} images in {:.1f} s; footprint {} MB, peak {} MB; resident {} images / {} MB",
            mImages.size(),
            ms(now - b.created) / 1000.0,
            fp >> 20,
            peak >> 20,
            count,
            bytes >> 20
        );

        const auto groupStart = chrono::steady_clock::now();
        groupSimilarImages();
        tlog::info("BENCH grouping {} images took {:.1f} ms", mImages.size(), ms(chrono::steady_clock::now() - groupStart));

        // Collapse / expand without keystrokes: count visible rows after each step.
        const auto visibleRows = [&] {
            updateFilter();
            size_t n = 0;
            for (auto* c : mImageButtonContainer->children()) {
                n += c->visible() ? 1 : 0;
            }
            return n;
        };
        size_t firstGroup = 0, firstGroupSize = 0, singles = 0;
        unordered_set<size_t> groups;
        for (const auto& image : mImages) {
            const size_t g = image->similarityGroup();
            singles += g == 0 ? 1 : 0;
            if (g != 0) {
                groups.insert(g);
                firstGroup = firstGroup == 0 ? g : firstGroup;
                firstGroupSize += g == firstGroup ? 1 : 0;
            }
        }
        const size_t all = visibleRows();
        toggleGroupCollapsed(firstGroup);
        const size_t oneCollapsed = visibleRows();
        setAllGroupsCollapsed(true);
        const size_t allCollapsed = visibleRows();
        toggleGroupCollapsed(firstGroup);
        const size_t oneExpanded = visibleRows();
        setAllGroupsCollapsed(false);
        const size_t back = visibleRows();
        const bool ok = oneCollapsed == all - (firstGroupSize - 1) && allCollapsed == singles + groups.size() &&
            oneExpanded == allCollapsed + (firstGroupSize - 1) && back == all;
        tlog::info(
            "BENCH collapse rows: all {} | group {} collapsed {} | all collapsed {} | group {} expanded {} | expanded {} -> {}",
            all, firstGroup, oneCollapsed, allCollapsed, firstGroup, oneExpanded, back, ok ? "OK" : "WRONG"
        );

        b.phase = 1;
        b.step = 0;
        b.order.resize(mImages.size());
        iota(b.order.begin(), b.order.end(), 0);
        startStep();
        return;
    }

    if (b.phase == 1 || b.phase == 2) {
        const bool ready = mCurrentImage == b.target && b.target->pixelsResident();
        if (!ready) {
            if (ms(now - b.stepStart) > 30000) {
                tlog::error("BENCH step {} timed out", b.step);
                b.latencies[b.phase].push_back({30000.0, b.targetWasResident});
            } else {
                return;
            }
        } else if (!b.waitedFrame) {
            b.waitedFrame = true; // this frame draws (and uploads) it; measure on the next one
            return;
        } else {
            b.latencies[b.phase].push_back({ms(now - b.stepStart), b.targetWasResident});
            if (!b.targetWasResident) {
                // The pixels read back must be the pixels first loaded: compare at the 4096 signature samples.
                ++b.readBackChecked;
                const auto again = computeSignature(*b.target);
                b.readBackMismatches += again.ranks != b.target->signature().ranks || again.captureTime != b.target->signature().captureTime;
            }
            if (getenv("LUCENT_BENCH_STEPS")) {
                tlog::info("BENCH step {}.{} {:.1f} ms footprint {} MB", b.phase, b.step, b.latencies[b.phase].back().first, physFootprint().first >> 20);
            }
        }

        if (++b.step < b.order.size()) {
            startStep();
            return;
        }

        if (b.phase == 1) {
            b.phase = 2;
            b.step = 0;
            mt19937 rng{7};
            b.order.resize(std::min<size_t>(40, mImages.size()));
            for (auto& o : b.order) {
                o = rng() % mImages.size();
            }
            startStep();
            return;
        }

        b.phase = 3;
        const auto report = [&](int phase, const char* name) {
            for (const bool resident : {true, false}) {
                vector<double> v;
                for (const auto& [t, r] : b.latencies[phase]) {
                    if (r == resident) {
                        v.push_back(t);
                    }
                }
                if (v.empty()) {
                    continue;
                }
                ranges::sort(v);
                const auto pct = [&](double p) { return v[std::min(v.size() - 1, (size_t)(p * (v.size() - 1) + 0.5))]; };
                tlog::info(
                    "BENCH {} {}: n={} p50={:.1f} ms p95={:.1f} ms max={:.1f} ms",
                    name,
                    resident ? "resident" : "read back",
                    v.size(),
                    pct(0.5),
                    pct(0.95),
                    v.back()
                );
            }
        };
        report(1, "sequential");
        report(2, "random");

        const auto [fp, peak] = physFootprint();
        const auto [count, bytes] = residentStats();
        tlog::info(
            "BENCH end: footprint {} MB, peak {} MB, budget {} MB, resident {} of {} images / {} MB",
            fp >> 20,
            peak >> 20,
            mPixelBudgetBytes >> 20,
            count,
            mImages.size(),
            bytes >> 20
        );
        tlog::info("BENCH read-back check: {} images, {} mismatches", b.readBackChecked, b.readBackMismatches);
        tlog::info("BENCH done");
        set_visible(false);
    }
}

} // namespace tev
