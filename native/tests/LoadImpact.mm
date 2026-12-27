// How much does decoding many RAW files disturb OTHER apps? A second process (the "neighbour") does a small fixed job every 8 ms, like an app
// that draws at 120 Hz, and reports how long each job took. Usage: load-impact <policy> <file...>   policy: idle | old | wide | gentle | quiet
//   old    4 decodes at once, one-core demosaic, default QoS (what the installed Lucent does)
//   wide   4 decodes at once, multi-core demosaic, default QoS (fast, no manners)
//   gentle 1 decode at once, multi-core demosaic, utility QoS
//   quiet  1 decode at once, one core, background QoS (efficiency cores, low disk priority)
#include <libraw/libraw.h>
#import <Foundation/Foundation.h>
#include <atomic>
#include <functional>
#include <chrono>
#include <pthread.h>
#include <signal.h>
#include <spawn.h>
#include <sys/resource.h>
#include <sys/wait.h>
#include <thread>
#include <vector>
#include <algorithm>
#include <string>
using C = std::chrono::steady_clock;
extern char** environ;
static double ms(C::time_point a) { return std::chrono::duration<double, std::milli>(C::now() - a).count(); }
static volatile sig_atomic_t stopNow = 0;
static void neighbour() {
    signal(SIGTERM, [](int) { stopNow = 1; });
    std::vector<double> job, late; volatile double x = 1; auto next = C::now();
    while (!stopNow && getppid() != 1) {
        next += std::chrono::milliseconds(8); std::this_thread::sleep_until(next); late.push_back(ms(next));
        auto t = C::now(); for (int i = 0; i < 700000; ++i) x = x * 1.0000001 + 1e-9; job.push_back(ms(t));
        if (C::now() > next + std::chrono::milliseconds(8)) next = C::now();
    }
    auto q = [](std::vector<double>& v, double p) { std::sort(v.begin(), v.end()); return v[std::min(v.size() - 1, size_t(p * v.size()))]; };
    size_t missed = 0; for (size_t i = 0; i < job.size(); ++i) missed += job[i] + late[i] > 8.0;
    double m = 100.0 * missed / job.size();
    printf("neighbour: job p50 %.2f p95 %.2f p99 %.2f ms, wake-up late p99 %.2f ms, frames over 8 ms %.1f %%\n", q(job, .5), q(job, .95), q(job, .99), q(late, .99), m);
    fflush(stdout);
}
int main(int argc, char** argv) {
    std::string policy = argc > 1 ? argv[1] : "";
    if (policy == "neighbour") { neighbour(); return 0; }
    pid_t pid; char mode[] = "neighbour"; char* av[] = {argv[0], mode, nullptr};
    if (posix_spawn(&pid, argv[0], nullptr, nullptr, av, environ)) return 1;
    std::this_thread::sleep_for(std::chrono::milliseconds(300));
    const int jobs = policy == "old" || policy == "wide" ? 4 : 1;
    const qos_class_t qos = policy == "gentle" ? QOS_CLASS_UTILITY : policy == "quiet" ? QOS_CLASS_BACKGROUND : QOS_CLASS_DEFAULT;
    std::atomic<int> next{2}; auto t = C::now();
    if (policy == "idle") std::this_thread::sleep_for(std::chrono::seconds(4));
    else {
        std::vector<pthread_t> w(jobs); pthread_attr_t attr; pthread_attr_init(&attr); pthread_attr_setstacksize(&attr, 8 << 20); // a LibRaw object is too big for the 512 KB default
        std::function<void()> work = [&] {
            pthread_set_qos_class_self_np(qos, 0);
            if (policy == "quiet") setiopolicy_np(IOPOL_TYPE_DISK, IOPOL_SCOPE_THREAD, IOPOL_UTILITY);
            for (int i; (i = next++) < argc;) @autoreleasepool {
                NSData* d = [NSData dataWithContentsOfFile:@(argv[i])]; LibRaw r; r.imgdata.params.use_camera_matrix = 1; r.imgdata.params.use_camera_wb = 1;
                if (r.open_buffer((void*)d.bytes, d.length) || r.unpack() || r.dcraw_process()) printf("failed %s\n", argv[i]);
            }
        };
        for (auto& x : w) pthread_create(&x, &attr, [](void* f) -> void* { (*(std::function<void()>*)f)(); return nullptr; }, &work);
        for (auto& x : w) pthread_join(x, nullptr);
    }
    const double wall = ms(t); rusage u; getrusage(RUSAGE_SELF, &u);
    const double cpu = u.ru_utime.tv_sec * 1e3 + u.ru_utime.tv_usec / 1e3 + u.ru_stime.tv_sec * 1e3 + u.ru_stime.tv_usec / 1e3;
    printf("%-7s %2d files  wall %5.0f ms  CPU %6.0f ms  average cores %.1f  peak memory %.1f GB | ", policy.c_str(), policy == "idle" ? 0 : argc - 2, wall, cpu, cpu / wall, u.ru_maxrss / 1e9); fflush(stdout);
    kill(pid, SIGTERM); waitpid(pid, nullptr, 0);
}
