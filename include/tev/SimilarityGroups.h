// Lucent: group similar images (exposure brackets, repeated shots of the same scene).
#pragma once

#include <array>
#include <optional>
#include <span>
#include <string_view>
#include <vector>

namespace tev {

inline constexpr size_t SIGNATURE_GRID = 16;
inline constexpr float DEFAULT_SIMILARITY_THRESHOLD = 0.8f;
inline constexpr double DEFAULT_BRACKET_SECONDS = 3.0;
// groupSimilar() is O(n^2) memory and O(n^3) time. Above this many images it does nothing, so the UI cannot freeze for minutes.
inline constexpr size_t MAX_GROUPED_IMAGES = 1500;

struct ImageSignature {
    // Ranks of the mean luminance of a 16x16 grid of cells, normalized to zero mean and unit variance. Ranks do not change under any
    // monotonic tone change, so all frames of an exposure bracket get nearly the same signature.
    std::array<float, SIGNATURE_GRID * SIGNATURE_GRID> ranks{};
    bool valid = false;
    // Capture time in seconds (EXIF DateTimeOriginal + SubSecTimeOriginal). Only differences are used, so the time zone does not matter.
    std::optional<double> captureTime;
};

// `cellLuminance` holds SIGNATURE_GRID * SIGNATURE_GRID mean luminance values, row by row.
ImageSignature signatureFromCells(std::span<const float> cellLuminance);

// Parses "YYYY:MM:DD HH:MM:SS" plus optional sub-second digits such as "709".
std::optional<double> parseExifTime(std::string_view dateTime, std::string_view subSec = {});

// Spearman correlation of two signatures in [-1, 1]. Images captured within `bracketSeconds` of each other count as 1.
float similarity(const ImageSignature& a, const ImageSignature& b, double bracketSeconds = DEFAULT_BRACKET_SECONDS);

// Average-linkage clustering: two groups merge while the mean similarity of all their image pairs is >= threshold. Returns one group
// index per signature, numbered 0..k-1 in order of first appearance.
std::vector<size_t> groupSimilar(
    std::span<const ImageSignature> signatures, float threshold = DEFAULT_SIMILARITY_THRESHOLD, double bracketSeconds = DEFAULT_BRACKET_SECONDS
);

} // namespace tev
