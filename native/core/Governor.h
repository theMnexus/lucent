// Lucent native: how much of the Mac the app may use right now. GPLv3.
// Opening many files must never slow down other apps. So only the image the user waits for gets several cores, neighbours are prepared one
// at a time at low priority, everything else is not decoded at all, and under load or memory pressure the app takes even less.
#pragma once
#include <cstddef>
#include <functional>

namespace lucent {

enum class Load : int { Free = 0, Busy, Tight };

struct Readings {
    double othersCpu = 0;       // share of all cores used by other processes, 0 to 1
    bool memoryPressure = false; // the system reported a warning or worse
    bool hot = false;            // thermal state serious or worse
    bool lowPower = false;       // low power mode
};

struct Plan {
    int waitingLanes;    // threads for the image the user waits for
    int neighbourLanes;  // threads for a neighbour
    bool neighbours;     // may neighbours be decoded ahead?
    bool sweep;          // may the grouping pass run?
    size_t textures;     // images that keep a GPU texture
    bool keepUnprotected; // may pixels of images that are not on screen stay in memory?
};

Load judge(const Readings& r);
Plan planFor(Load load, int performanceCores);

void startGovernor(std::function<void()> onChange); // main thread; onChange runs on the main thread when the load level changes
void setBatchMode(bool enabled);                    // --convert-to: the user waits for the whole batch
Load currentLoad();                                 // cheap; measures at most once per second
Plan currentPlan();
int workerThreads();                                // size of the thread pools
void overrideReadings(const Readings* r);           // tests only; nullptr = measure again

// Task priorities, shared with ThreadPool.cpp, which turns them into a scheduling class for the running thread.
inline constexpr int PRIORITY_WAITING = 1 << 28;
inline constexpr int PRIORITY_NEIGHBOUR = 1 << 27;
inline constexpr int PRIORITY_SWEEP = -(1 << 27);

} // namespace lucent

extern "C" int lucentDecodeLanes(void); // threads one decode may use, from the class of the calling thread. Used by libraw/ahd_demosaic_parallel.cpp
