/*
 * tev -- the EDR viewer
 *
 * Copyright (C) 2025 Thomas Müller <contact@tom94.net>
 *
 * This program is free software: you can redistribute it and/or modify
 * it under the terms of the GNU General Public License as published by
 * the Free Software Foundation, version 3.
 *
 * This program is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
 * GNU General Public License for more details.
 *
 * You should have received a copy of the GNU General Public License
 * along with this program.  If not, see <http://www.gnu.org/licenses/>.
 */

// Lucent native: copy of ../src/ThreadPool.cpp with two changes: the pool leaves cores to other apps (workerThreads), and each task runs in
// the scheduling class of its priority, so work nobody waits for goes to the efficiency cores first.
#include "Governor.h"
#include <tev/ThreadPool.h>

#include <pthread.h>
#include <sys/qos.h>

#include <chrono>

using namespace std;

namespace tev {

static qos_class_t classFor(int priority) {
    if (priority >= lucent::PRIORITY_WAITING) return QOS_CLASS_USER_INITIATED;
    return priority <= lucent::PRIORITY_SWEEP / 2 ? QOS_CLASS_BACKGROUND : QOS_CLASS_UTILITY;
}

ThreadPool::ThreadPool() : ThreadPool{(size_t)lucent::workerThreads()} {}

ThreadPool::ThreadPool(size_t maxNumThreads, bool force) {
    if (!force) {
        maxNumThreads = min((size_t)thread::hardware_concurrency(), maxNumThreads);
    }

    mNumTasksInSystem.store(0);
    startThreads(maxNumThreads);
}

ThreadPool::~ThreadPool() {
    waitUntilFinished();
    shutdown();

    // Workers take themselves out of the list, so it may only be read under its lock.
    const auto running = [this] {
        const scoped_lock lock{mThreadsMutex};
        return mThreads.size();
    };
    while (running() > 0) {
        this_thread::sleep_for(1ms);
    }
    const scoped_lock last{mThreadsMutex}; // the last worker has let go of the lock
}

void ThreadPool::startThreads(size_t num) {
    const scoped_lock lock{mThreadsMutex};
    if (mShuttingDown) {
        return;
    }

    mNumThreads += num;
    for (size_t i = mThreads.size(); i < mNumThreads; ++i) {
        mThreads.emplace_back([this] {
            const auto id = this_thread::get_id();
            // tlog::debug("Spawning thread pool thread {}", id);

            qos_class_t current = QOS_CLASS_UNSPECIFIED;
            while (true) {
                QueuedTask task = {};
                while (!mTaskQueueSemaphore.wait()) {}

                {
                    const scoped_lock taskQueueLock{mTaskQueueMutex};
                    TEV_ASSERT(!mTaskQueue.empty(), "Task queue was empty after semaphore wait.");

                    task = mTaskQueue.pop();
                }

                if (const auto wanted = classFor(task.priority); wanted != current) {
                    pthread_set_qos_class_self_np(wanted, 0);
                    current = wanted;
                }

                task.fun();
                mNumTasksInSystem--;

                if (task.stopToken) {
                    break;
                }
            }

            // tlog::debug("Shutting down thread pool thread {}", id);

            // Remove oneself from the thread pool.
            const scoped_lock threadsLock{mThreadsMutex};

            const auto it = ranges::find(mThreads, id, [](const auto& t) { return t.get_id(); });
            TEV_ASSERT(it != mThreads.end(), "Thread not found in thread pool.");

            // Thread must be detached, otherwise running our own constructor while still running would result in errors.
            thread self = std::move(*it);
            mThreads.erase(it);

            self.detach();
        });
    }
}

bool ThreadPool::tryRunOneTask() {
    if (!mTaskQueueSemaphore.tryWait()) {
        return false;
    }

    QueuedTask task;
    {
        const std::scoped_lock lock{mTaskQueueMutex};
        TEV_ASSERT(!mTaskQueue.empty(), "Task queue empty after successful tryWait.");

        if (mTaskQueue.top().stopToken) {
            // Hand off stop tokens to actual thread pool threads, not draining callers
            mTaskQueueSemaphore.signal();
            return false;
        }

        task = mTaskQueue.pop();
    }

    task.fun();
    --mNumTasksInSystem;
    return true;
}

void ThreadPool::shutdownThreads(size_t num) {
    mNumThreads -= num;
    for (size_t i = 0; i < num; ++i) {
        enqueueStopToken();
    }
}

void ThreadPool::shutdown() {
    shutdownThreads(mNumThreads);
    mShuttingDown = true;
}

void ThreadPool::waitUntilFinished() {
    while (mNumThreads > 0 && mNumTasksInSystem > 0) {
        this_thread::sleep_for(1ms);
    }
}

void ThreadPool::waitUntilFinishedFor(const chrono::microseconds duration) {
    const auto now = chrono::steady_clock::now();
    while (mNumThreads > 0 && mNumTasksInSystem > 0 && chrono::steady_clock::now() - now < duration) {
        this_thread::sleep_for(1ms);
    }
}

} // namespace tev
