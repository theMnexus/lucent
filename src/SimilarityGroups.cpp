// Lucent: group similar images (exposure brackets, repeated shots of the same scene).
#include <tev/SimilarityGroups.h>

#include <algorithm>
#include <charconv>
#include <cmath>
#include <ctime>
#include <limits>
#include <numeric>

using namespace std;

#ifdef _WIN32
#    define timegm _mkgmtime
#endif

namespace tev {

ImageSignature signatureFromCells(span<const float> cellLuminance) {
    ImageSignature result;
    const size_t n = result.ranks.size();
    if (cellLuminance.size() != n || ranges::any_of(cellLuminance, [](float v) { return !isfinite(v); })) {
        return result;
    }

    array<size_t, SIGNATURE_GRID * SIGNATURE_GRID> order;
    iota(order.begin(), order.end(), 0);
    ranges::stable_sort(order, [&](size_t a, size_t b) { return cellLuminance[a] < cellLuminance[b]; });
    for (size_t rank = 0; rank < n; ++rank) {
        result.ranks[order[rank]] = (float)rank;
    }

    // Ranks 0..n-1 always have the same mean and variance.
    const float mean = (n - 1) * 0.5f;
    const float stddev = sqrt(((float)n * n - 1) / 12.0f);
    for (auto& r : result.ranks) {
        r = (r - mean) / stddev;
    }

    // A flat image (all cells equal) has no structure to compare.
    result.valid = ranges::minmax(cellLuminance).max > ranges::minmax(cellLuminance).min;
    return result;
}

optional<double> parseExifTime(string_view dateTime, string_view subSec) {
    // "YYYY:MM:DD HH:MM:SS"
    if (dateTime.size() < 19) {
        return nullopt;
    }

    const auto num = [&](size_t pos, size_t len) -> optional<int> {
        int v = 0;
        const auto* begin = dateTime.data() + pos;
        const auto [ptr, ec] = from_chars(begin, begin + len, v);
        return ec == errc{} && ptr == begin + len ? optional{v} : nullopt;
    };

    const auto y = num(0, 4), mo = num(5, 2), d = num(8, 2), h = num(11, 2), mi = num(14, 2), s = num(17, 2);
    if (!y || !mo || !d || !h || !mi || !s || *y < 1900) {
        return nullopt;
    }

    tm t{};
    t.tm_year = *y - 1900;
    t.tm_mon = *mo - 1;
    t.tm_mday = *d;
    t.tm_hour = *h;
    t.tm_min = *mi;
    t.tm_sec = *s;
    double seconds = (double)timegm(&t);

    size_t digits = 0;
    double frac = 0.0, scale = 0.1;
    for (char c : subSec) {
        if (c < '0' || c > '9' || digits >= 6) {
            break;
        }
        frac += (c - '0') * scale;
        scale *= 0.1;
        ++digits;
    }

    return seconds + frac;
}

float similarity(const ImageSignature& a, const ImageSignature& b, double bracketSeconds) {
    if (a.captureTime && b.captureTime && abs(*a.captureTime - *b.captureTime) <= bracketSeconds) {
        return 1.0f;
    }

    if (!a.valid || !b.valid) {
        return 0.0f;
    }

    float dot = 0.0f;
    for (size_t i = 0; i < a.ranks.size(); ++i) {
        dot += a.ranks[i] * b.ranks[i];
    }

    return dot / a.ranks.size();
}

vector<size_t> groupSimilar(span<const ImageSignature> signatures, float threshold, double bracketSeconds) {
    const size_t n = signatures.size();
    if (n > MAX_GROUPED_IMAGES) {
        vector<size_t> each(n);
        iota(each.begin(), each.end(), 0);
        return each; // every image on its own
    }

    // ponytail: O(n^3) average linkage on a dense n*n matrix. ~1 s for 1000 images. Use nearest-neighbor chains if lists get larger.
    vector<float> pairSum(n * n, 0.0f);
    for (size_t i = 0; i < n; ++i) {
        for (size_t j = i + 1; j < n; ++j) {
            pairSum[i * n + j] = pairSum[j * n + i] = similarity(signatures[i], signatures[j], bracketSeconds);
        }
    }

    vector<size_t> clusterOf(n), clusterSize(n, 1);
    iota(clusterOf.begin(), clusterOf.end(), 0);
    vector<bool> alive(n, true);

    while (true) {
        float best = threshold;
        size_t bestA = n, bestB = n;
        for (size_t a = 0; a < n; ++a) {
            if (!alive[a]) {
                continue;
            }

            for (size_t b = a + 1; b < n; ++b) {
                if (!alive[b]) {
                    continue;
                }

                const float mean = pairSum[a * n + b] / (float)(clusterSize[a] * clusterSize[b]);
                if (mean >= best) {
                    best = mean;
                    bestA = a;
                    bestB = b;
                }
            }
        }

        if (bestA == n) {
            break;
        }

        for (size_t k = 0; k < n; ++k) {
            pairSum[bestA * n + k] += pairSum[bestB * n + k];
            pairSum[k * n + bestA] = pairSum[bestA * n + k];
        }

        alive[bestB] = false;
        clusterSize[bestA] += clusterSize[bestB];
        for (auto& c : clusterOf) {
            if (c == bestB) {
                c = bestA;
            }
        }
    }

    // Renumber 0..k-1 by first appearance.
    vector<size_t> result(n), remap(n, numeric_limits<size_t>::max());
    size_t next = 0;
    for (size_t i = 0; i < n; ++i) {
        auto& id = remap[clusterOf[i]];
        if (id == numeric_limits<size_t>::max()) {
            id = next++;
        }
        result[i] = id;
    }

    return result;
}

} // namespace tev
