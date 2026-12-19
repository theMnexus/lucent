// Lucent: self-check for src/PixelBudget.cpp. Build target: pixel-budget-test (not built by default).
#include <tev/PixelBudget.h>

#include <cassert>
#include <cstdio>
#include <vector>

using namespace tev;

int main() {
    constexpr size_t MB = 1024 * 1024;

    // Under budget: nothing to evict.
    std::vector<PixelBudgetItem> items = {{100 * MB, true, 5, 0}, {100 * MB, false, 0, 3}};
    assert(evictionOrder(items, 300 * MB).empty());

    // Over budget: never-shown first, then oldest shown; farthest first among equals; protected and evicted items never.
    items = {
        {100 * MB, true, 9, 0},  // 0 current: protected
        {100 * MB, false, 3, 1}, // 1 shown at tick 3
        {100 * MB, false, 0, 2}, // 2 never shown, near
        {100 * MB, false, 0, 7}, // 3 never shown, far
        {0, false, 0, 9},        // 4 already evicted
        {100 * MB, false, 1, 5}, // 5 shown at tick 1
    };
    const auto order = evictionOrder(items, 250 * MB);
    assert((order == std::vector<size_t>{3, 2, 5, 1}));

    // Budget from memory size and override.
    assert(defaultPixelBudgetBytes(48ull << 30, nullptr) == 8192 * MB);
    assert(defaultPixelBudgetBytes(16ull << 30, "") == 4096 * MB);
    assert(defaultPixelBudgetBytes(2ull << 30, nullptr) == 1024 * MB);
    assert(defaultPixelBudgetBytes(48ull << 30, "2048") == 2048 * MB);
    assert(defaultPixelBudgetBytes(48ull << 30, "abc") == 8192 * MB);
    assert(defaultPixelBudgetBytes(48ull << 30, "10") == 8192 * MB); // below 64 MB is ignored

    std::puts("pixel-budget-test: all checks passed");
    return 0;
}
