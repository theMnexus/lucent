#include "Governor.h"
#import <Foundation/Foundation.h>
#include <algorithm>
#include <atomic>
#include <chrono>
#include <mach/mach.h>
#include <mutex>
#include <optional>
#include <sys/resource.h>
#include <sys/sysctl.h>

namespace lucent {

static std::atomic<int> sLoad{0};
static std::atomic<bool> sMemory{false}, sBatch{false};
static std::function<void()> sOnChange;
static std::mutex sMutex;
static std::optional<Readings> sOverride;

static int performanceCores() {
    static const int cores = [] {
        int n = 0; size_t len = sizeof(n);
        if (sysctlbyname("hw.perflevel0.logicalcpu", &n, &len, nullptr, 0) || n < 1) n = (int)NSProcessInfo.processInfo.activeProcessorCount;
        return n;
    }();
    return cores;
}

Load judge(const Readings& r) {
    if (r.memoryPressure) return Load::Tight;
    return r.othersCpu >= 0.5 || r.hot || r.lowPower ? Load::Busy : Load::Free;
}

Plan planFor(Load load, int cores) {
    const int most = std::max(2, cores - 2); // always leave two fast cores to the other apps
    switch (load) {
        case Load::Free: return {most, std::min(2, most), true, true, 4, true};
        case Load::Busy: return {std::max(2, most / 2), 1, true, true, 3, true}; // the grouping pass is one small preview at a time at the lowest class: it need not wait
        case Load::Tight: return {2, 1, false, false, 2, false};
    }
    return {2, 1, false, false, 2, false};
}

// CPU share of the other processes since the last call: all busy ticks minus our own time. The first call, or one after a long pause, uses
// the one-minute load average instead, because the difference would describe the past.
static double othersCpu() {
    static uint64_t lastBusy = 0, lastTotal = 0; static double lastOwn = 0; static std::chrono::steady_clock::time_point lastTime;
    host_cpu_load_info_data_t info; mach_msg_type_number_t count = HOST_CPU_LOAD_INFO_COUNT;
    if (host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, (host_info_t)&info, &count) != KERN_SUCCESS) return 0;
    const uint64_t busy = (uint64_t)info.cpu_ticks[CPU_STATE_USER] + info.cpu_ticks[CPU_STATE_SYSTEM] + info.cpu_ticks[CPU_STATE_NICE];
    const uint64_t total = busy + info.cpu_ticks[CPU_STATE_IDLE];
    rusage u; getrusage(RUSAGE_SELF, &u);
    const double own = u.ru_utime.tv_sec + u.ru_utime.tv_usec / 1e6 + u.ru_stime.tv_sec + u.ru_stime.tv_usec / 1e6;
    const auto now = std::chrono::steady_clock::now();
    const double cores = (double)NSProcessInfo.processInfo.activeProcessorCount;
    double result;
    if (lastTotal && total > lastTotal && now - lastTime < std::chrono::seconds(6)) {
        const double seconds = std::chrono::duration<double>(now - lastTime).count();
        result = (double)(busy - lastBusy) / (double)(total - lastTotal) - (own - lastOwn) / (seconds * cores);
    } else {
        double average[1] = {0}; getloadavg(average, 1);
        result = average[0] / cores;
    }
    lastBusy = busy; lastTotal = total; lastOwn = own; lastTime = now;
    return std::clamp(result, 0.0, 1.0);
}

Load currentLoad() {
    static std::chrono::steady_clock::time_point last; static bool measured = false;
    const std::lock_guard lock{sMutex};
    const auto now = std::chrono::steady_clock::now();
    if (sOverride) {
        sLoad = (int)judge(*sOverride);
    } else if (!measured || now - last >= std::chrono::seconds(1)) {
        measured = true; last = now;
        Readings r;
        r.othersCpu = othersCpu();
        r.memoryPressure = sMemory;
        r.hot = NSProcessInfo.processInfo.thermalState >= NSProcessInfoThermalStateSerious;
        r.lowPower = NSProcessInfo.processInfo.lowPowerModeEnabled;
        sLoad = (int)judge(r);
    }
    return (Load)sLoad.load();
}

Plan currentPlan() { return planFor(currentLoad(), performanceCores()); }
int workerThreads() { return std::max(2, performanceCores() - 2); }
void setBatchMode(bool enabled) { sBatch = enabled; }

void overrideReadings(const Readings* r) {
    { const std::lock_guard lock{sMutex}; sOverride = r ? std::optional{*r} : std::nullopt; }
    currentLoad();
    if (sOnChange) sOnChange();
}

void startGovernor(std::function<void()> onChange) {
    sOnChange = std::move(onChange);
    static dispatch_source_t source;
    if (source) return;
    source = dispatch_source_create(DISPATCH_SOURCE_TYPE_MEMORYPRESSURE, 0, DISPATCH_MEMORYPRESSURE_NORMAL | DISPATCH_MEMORYPRESSURE_WARN | DISPATCH_MEMORYPRESSURE_CRITICAL, dispatch_get_main_queue());
    dispatch_source_set_event_handler(source, ^{
        const bool pressure = (dispatch_source_get_data(source) & (DISPATCH_MEMORYPRESSURE_WARN | DISPATCH_MEMORYPRESSURE_CRITICAL)) != 0;
        if (sMemory.exchange(pressure) != pressure) {
            sLoad = (int)(pressure ? Load::Tight : Load::Free);
            if (sOnChange) sOnChange();
        }
    });
    dispatch_resume(source);
}

} // namespace lucent

int lucentDecodeLanes(void) {
    const auto plan = lucent::planFor((lucent::Load)lucent::sLoad.load(), lucent::performanceCores());
    if (lucent::sBatch) return lucent::planFor(lucent::Load::Free, lucent::performanceCores()).neighbourLanes;
    switch (qos_class_self()) {
        case QOS_CLASS_BACKGROUND: return 1;
        case QOS_CLASS_UTILITY: return plan.neighbourLanes;
        default: return plan.waitingLanes;
    }
}
