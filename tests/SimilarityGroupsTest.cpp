// Lucent: self-check for src/SimilarityGroups.cpp. Build target: similarity-test (not built by default).
#include <tev/SimilarityGroups.h>

#include <cassert>
#include <cmath>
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

    std::puts("similarity-test: all checks passed");
    return 0;
}
