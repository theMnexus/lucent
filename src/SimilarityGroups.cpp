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

    // Average linkage with a cached best partner per cluster: the same merges as rescanning all pairs every round (the globally best
    // pair merges first), but a merge only recomputes the rows whose best partner changed. About O(n^2) instead of O(n^3).
    vector<float> pairSum(n * n, 0.0f);
    for (size_t i = 0; i < n; ++i) {
        for (size_t j = i + 1; j < n; ++j) {
            pairSum[i * n + j] = pairSum[j * n + i] = similarity(signatures[i], signatures[j], bracketSeconds);
        }
    }

    vector<size_t> clusterOf(n), clusterSize(n, 1);
    iota(clusterOf.begin(), clusterOf.end(), 0);
    vector<char> alive(n, 1);

    const auto mean = [&](size_t a, size_t b) { return pairSum[a * n + b] / (float)(clusterSize[a] * clusterSize[b]); };

    constexpr size_t NONE = numeric_limits<size_t>::max();
    vector<size_t> best(n, NONE);
    vector<float> bestValue(n, -numeric_limits<float>::infinity());
    const auto updateBest = [&](size_t a) {
        best[a] = NONE;
        bestValue[a] = -numeric_limits<float>::infinity();
        for (size_t b = 0; b < n; ++b) {
            if (b != a && alive[b]) {
                const float v = mean(a, b);
                // Ties go to the lower index, like a row-major scan.
                if (v > bestValue[a] || (v == bestValue[a] && b < best[a])) {
                    bestValue[a] = v;
                    best[a] = b;
                }
            }
        }
    };

    for (size_t a = 0; a < n; ++a) {
        updateBest(a);
    }

    while (true) {
        size_t a = NONE;
        for (size_t k = 0; k < n; ++k) {
            if (alive[k] && best[k] != NONE && bestValue[k] >= threshold && (a == NONE || bestValue[k] > bestValue[a])) {
                a = k;
            }
        }

        if (a == NONE) {
            break;
        }

        size_t b = best[a];
        if (b < a) {
            swap(a, b); // keep the lower index, like the plain scan
        }

        for (size_t k = 0; k < n; ++k) {
            pairSum[a * n + k] += pairSum[b * n + k];
            pairSum[k * n + a] = pairSum[a * n + k];
        }

        alive[b] = 0;
        clusterSize[a] += clusterSize[b];
        for (auto& c : clusterOf) {
            if (c == b) {
                c = a;
            }
        }

        updateBest(a);
        for (size_t k = 0; k < n; ++k) {
            if (!alive[k] || k == a) {
                continue;
            }

            if (best[k] == a || best[k] == b) {
                updateBest(k); // its partner changed: rescan
            } else if (const float v = mean(k, a); v > bestValue[k] || (v == bestValue[k] && a < best[k])) {
                bestValue[k] = v;
                best[k] = a;
            }
        }
    }

    // Renumber 0..k-1 by first appearance.
    vector<size_t> result(n), remap(n, NONE);
    size_t next = 0;
    for (size_t i = 0; i < n; ++i) {
        auto& id = remap[clusterOf[i]];
        if (id == NONE) {
            id = next++;
        }
        result[i] = id;
    }

    return result;
}

} // namespace tev
