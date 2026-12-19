// Lucent: which decoded images to evict when the pixel memory budget is exceeded.
#include <tev/PixelBudget.h>

#include <algorithm>
#include <cstdlib>
#include <numeric>

using namespace std;

namespace tev {

vector<size_t> evictionOrder(span<const PixelBudgetItem> items, size_t budgetBytes) {
    size_t total = 0;
    for (const auto& item : items) {
        total += item.bytes;
    }

    vector<size_t> candidates;
    for (size_t i = 0; i < items.size(); ++i) {
        if (items[i].bytes > 0 && !items[i].protectedItem) {
            candidates.push_back(i);
        }
    }

    ranges::sort(candidates, [&](size_t a, size_t b) {
        if (items[a].lastShown != items[b].lastShown) {
            return items[a].lastShown < items[b].lastShown;
        }
        return items[a].distance > items[b].distance;
    });

    // Return enough candidates to get under budget, assuming each one can be evicted. The caller continues down the list if one fails,
    // so hand over the full order.
    if (total <= budgetBytes) {
        return {};
    }

    return candidates;
}

size_t defaultPixelBudgetBytes(uint64_t physicalMemoryBytes, const char* overrideMb) {
    constexpr size_t MiB = 1024 * 1024;
    if (overrideMb && *overrideMb) {
        char* end = nullptr;
        const long long mb = strtoll(overrideMb, &end, 10);
        if (end && *end == '\0' && mb >= 64) {
            return (size_t)mb * MiB;
        }
    }

    const uint64_t quarter = physicalMemoryBytes / 4;
    return (size_t)clamp<uint64_t>(quarter, 1024 * MiB, 8192 * MiB);
}

} // namespace tev
