// Lucent: which decoded images to evict when the pixel memory budget is exceeded.
#pragma once

#include <cstddef>
#include <cstdint>
#include <span>
#include <vector>

namespace tev {

struct PixelBudgetItem {
    size_t bytes = 0;         // resident pixel bytes, 0 when evicted
    bool protectedItem = false; // current, reference, pending, recently viewed or a neighbor of the current image
    uint64_t lastShown = 0;   // 0 = never shown
    size_t distance = 0;      // distance from the current image in the list
};

// Indices of images to evict, in the order they should go, until the resident total fits into `budgetBytes`. Never-shown and
// long-unseen images go first; among equals, the image farthest from the current one goes first. Protected and evicted items are never
// returned. The caller may skip an index that turns out not to be evictable and continue with the next.
std::vector<size_t> evictionOrder(std::span<const PixelBudgetItem> items, size_t budgetBytes);

// Default budget: 25% of physical memory, between 1 GiB and 8 GiB. LUCENT_PIXEL_BUDGET_MB overrides it.
size_t defaultPixelBudgetBytes(uint64_t physicalMemoryBytes, const char* overrideMb);

} // namespace tev
