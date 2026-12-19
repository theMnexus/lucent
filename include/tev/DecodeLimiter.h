// Lucent: bound how many images decode at once. Decoding a camera RAW file needs several temporary full-size buffers, so opening
// hundreds of files at once used to add about 9 GB on top of the decoded images.
#pragma once

#include <tev/ThreadPool.h>

#include <coroutine>
#include <cstdint>
#include <cstdlib>
#include <mutex>
#include <queue>

namespace tev {

// Async counting semaphore. Waiters resume in priority order (highest first, then first come) on the global thread pool.
class PrioritySemaphore {
public:
    explicit PrioritySemaphore(int count) : mCount{count} {}

    auto acquire(int priority) {
        struct Awaiter {
            PrioritySemaphore& s;
            int priority;
            bool await_ready() const noexcept { return false; }
            bool await_suspend(std::coroutine_handle<> h) {
                const std::lock_guard lock{s.mMutex};
                if (s.mCount > 0) {
                    --s.mCount;
                    return false; // got a slot: keep running
                }
                s.mWaiters.push({priority, s.mSequence++, h});
                return true;
            }
            void await_resume() const noexcept {}
        };
        return Awaiter{*this, priority};
    }

    void release() {
        Waiter next;
        {
            const std::lock_guard lock{mMutex};
            if (mWaiters.empty()) {
                ++mCount;
                return;
            }
            next = mWaiters.top();
            mWaiters.pop();
        }
        ThreadPool::global().enqueueTask(next.handle, next.priority); // the slot passes straight to the waiter
    }

private:
    struct Waiter {
        int priority = 0;
        uint64_t sequence = 0;
        std::coroutine_handle<> handle;
        bool operator<(const Waiter& o) const { return priority == o.priority ? sequence > o.sequence : priority < o.priority; }
    };

    std::mutex mMutex;
    int mCount;
    uint64_t mSequence = 0;
    std::priority_queue<Waiter> mWaiters;
};

// Default 4 decodes at once. LUCENT_DECODE_LIMIT overrides it (1 to 64).
inline PrioritySemaphore& decodeLimiter() {
    static PrioritySemaphore limiter{[] {
        const char* env = std::getenv("LUCENT_DECODE_LIMIT");
        const int n = env ? std::atoi(env) : 0;
        return n >= 1 && n <= 64 ? n : 4;
    }()};
    return limiter;
}

// Holds a decode slot until it goes out of scope.
struct DecodeSlot {
    DecodeSlot() = default;
    DecodeSlot(const DecodeSlot&) = delete;
    DecodeSlot& operator=(const DecodeSlot&) = delete;
    ~DecodeSlot() { decodeLimiter().release(); }
};

} // namespace tev
