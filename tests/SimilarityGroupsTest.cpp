// Lucent: self-check for src/SimilarityGroups.cpp. Build target: similarity-test (not built by default).
#include <tev/SimilarityGroups.h>

#include <cassert>
#include <cmath>
#include <algorithm>
#include <cstdint>
#include <cstdio>
#include <random>
#include <vector>

using namespace tev;

static std::vector<float> scene(unsigned seed) {
    std::mt19937 rng{seed};
    std::uniform_real_distribution<float> u{0.01f, 1.0f};
    std::vector<float> cells(SIGNATURE_GRID * SIGNATURE_GRID);
    for (auto& c : cells) {
        c = u(rng);
    }
    return cells;
}

// An exposure change: scale, then clip highlights like an overexposed frame.
static std::vector<float> exposed(std::vector<float> cells, float stops) {
    for (auto& c : cells) {
        c = std::min(c * std::exp2(stops), 0.9f + 0.1f * c);
    }
    return cells;
}

// The previous O(n^3) implementation, kept as the reference: rescan every live pair each round, merge the best one.
static std::vector<size_t> groupSimilarReference(const std::vector<ImageSignature>& sigs, float threshold) {
    const size_t n = sigs.size();
    std::vector<float> sum(n * n, 0.0f);
    for (size_t i = 0; i < n; ++i) {
        for (size_t j = i + 1; j < n; ++j) {
            sum[i * n + j] = sum[j * n + i] = similarity(sigs[i], sigs[j], DEFAULT_BRACKET_SECONDS);
        }
    }
    std::vector<size_t> of(n), size(n, 1);
    for (size_t i = 0; i < n; ++i) {
        of[i] = i;
    }
    std::vector<bool> alive(n, true);
    while (true) {
        // The first pair (row-major) with the highest mean at or above the threshold.
        float best = threshold;
        size_t A = n, B = n;
        for (size_t a = 0; a < n; ++a) {
            for (size_t b = a + 1; b < n && alive[a]; ++b) {
                const float mean = sum[a * n + b] / (float)(size[a] * size[b]);
                if (alive[b] && (A == n ? mean >= best : mean > best)) {
                    best = mean;
                    A = a;
                    B = b;
                }
            }
        }
        if (A == n) {
            break;
        }
        for (size_t k = 0; k < n; ++k) {
            sum[A * n + k] += sum[B * n + k];
            sum[k * n + A] = sum[A * n + k];
        }
        alive[B] = false;
        size[A] += size[B];
        for (auto& c : of) {
            if (c == B) {
                c = A;
            }
        }
    }
    std::vector<size_t> out(n), remap(n, SIZE_MAX);
    size_t next = 0;
    for (size_t i = 0; i < n; ++i) {
        if (remap[of[i]] == SIZE_MAX) {
            remap[of[i]] = next++;
        }
        out[i] = remap[of[i]];
    }
    return out;
}

int main() {
    // Exposure brackets of one scene correlate strongly; different scenes do not.
    const auto a0 = signatureFromCells(scene(1)), a2 = signatureFromCells(exposed(scene(1), 2.0f)), b0 = signatureFromCells(scene(2));
    assert(a0.valid && a2.valid && b0.valid);
    assert(similarity(a0, a2) > 0.9f);
    assert(std::abs(similarity(a0, b0)) < 0.3f);

    // A flat (all black) frame has no structure.
    assert(!signatureFromCells(std::vector<float>(SIGNATURE_GRID * SIGNATURE_GRID, 0.0f)).valid);
    assert(!signatureFromCells(std::vector<float>(3, 1.0f)).valid);

    // EXIF time parsing.
    const auto t0 = parseExifTime("2026:07:13 09:59:38", "5");
    const auto t1 = parseExifTime("2026:07:13 10:00:01");
    assert(t0 && t1 && std::abs(*t1 - *t0 - 22.5) < 1e-6);
    assert(!parseExifTime("garbage"));
    assert(!parseExifTime("0000:00:00 00:00:00"));

    // Grouping: [A, A+2EV, B, black frame shot 1 s after B, A again] -> {A, A, A}, {B, B}.
    std::vector<ImageSignature> sigs = {a0, a2, b0, signatureFromCells(std::vector<float>(SIGNATURE_GRID * SIGNATURE_GRID, 0.0f)), a0};
    sigs[2].captureTime = 100.0;
    sigs[3].captureTime = 101.0;
    const auto g = groupSimilar(sigs);
    assert((g == std::vector<size_t>{0, 0, 1, 1, 0}));

    // Nothing in common: every image is its own group.
    const auto g2 = groupSimilar(std::vector<ImageSignature>{signatureFromCells(scene(3)), signatureFromCells(scene(4))});
    assert((g2 == std::vector<size_t>{0, 1}));
    assert(groupSimilar({}).empty());

    // Above the size limit nothing is grouped (and nothing is allocated quadratically).
    const std::vector<ImageSignature> many(MAX_GROUPED_IMAGES + 1, a0);
    const auto g3 = groupSimilar(many);
    assert(g3.size() == many.size() && g3.front() == 0 && g3.back() == many.size() - 1);

    // The fast clustering makes the same groups as the reference: 12 scenes x 1-6 exposures, shuffled, plus noise.
    for (unsigned trial = 0; trial < 20; ++trial) {
        std::mt19937 rng{100 + trial};
        std::vector<ImageSignature> set;
        for (unsigned sceneId = 0; sceneId < 12; ++sceneId) {
            const auto base = scene(1000 * trial + sceneId);
            const int frames = 1 + (int)(rng() % 6);
            for (int f = 0; f < frames; ++f) {
                auto cells = exposed(base, (float)f - 2.5f);
                std::normal_distribution<float> noise{0.0f, 0.02f};
                for (auto& c : cells) {
                    c = std::max(0.0f, c + noise(rng));
                }
                set.push_back(signatureFromCells(cells));
            }
        }
        std::shuffle(set.begin(), set.end(), rng);
        assert(groupSimilar(set) == groupSimilarReference(set, DEFAULT_SIMILARITY_THRESHOLD));

        // With capture times: brackets within 3 s are exact 1.0 ties, the case where merge order matters most.
        for (size_t i = 0; i < set.size(); ++i) {
            set[i].captureTime = (double)(i / 4) * 10.0 + (double)(i % 4);
        }
        assert(groupSimilar(set) == groupSimilarReference(set, DEFAULT_SIMILARITY_THRESHOLD));
    }

    std::puts("similarity-test: all checks passed");
    return 0;
}
