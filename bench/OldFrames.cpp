// Headless baseline of the current (nanogui) Lucent. Hidden window, never shown. Usage: old-baseline <rows> <file...>
#include <tev/ImageViewer.h>
#include <tev/ThreadPool.h>
#include <tev/imageio/ImageLoader.h>
#include <GLFW/glfw3.h>
#include <chrono>
#include <cstdio>
#include <sstream>
#include <algorithm>
using namespace std;
using namespace tev;
static ImageViewer* gViewer = nullptr;
namespace tev {
void scheduleToMainThread(const function<void()>& f) { if (gViewer) gViewer->scheduleToUiThread(f); }
void redrawWindow() {}
}
using Clock = chrono::steady_clock;
static double ms(Clock::time_point a) { return chrono::duration<double, milli>(Clock::now() - a).count(); }
static void mustStayHidden() { if (gViewer->visible()) { fprintf(stderr, "window became visible, abort\n"); _exit(9); } }
static void report(const char* what, vector<double> v) {
    ranges::sort(v);
    printf("  %-46s p50 %8.2f ms   p95 %8.2f ms   max %8.2f ms  (n=%zu)\n", what, v[v.size() / 2], v[min(v.size() - 1, v.size() * 95 / 100)], v.back(), v.size());
    fflush(stdout);
}

#include <nanogui/metal.h>
int main(int argc, char** argv) {
    tlog::Logger::global()->hideSeverity(tlog::ESeverity::Info); tlog::Logger::global()->hideSeverity(tlog::ESeverity::Success); tlog::Logger::global()->hideSeverity(tlog::ESeverity::Warning);
    glfwInitHint(GLFW_COCOA_MENUBAR, GLFW_FALSE);
    nanogui::init(true);
    auto loader = make_shared<BackgroundImagesLoader>();
    nanogui::ref<ImageViewer> viewer = new ImageViewer{{2560, 1400}, loader, weak_ptr<Ipc>{}, false, true, true};
    gViewer = viewer.get();
    viewer->setResizeWindowToFitImageOnLoad(false);
    mustStayHidden();
    auto t = Clock::now();
    for (int i = 1; i < argc; ++i) loader->enqueue(fs::path{argv[i]}, "", false);
    double first = 0; size_t want = argc - 1;
    while (viewer->mImages.size() < want && ms(t) < 45000) {
        viewer->draw_contents();
        if (!first && viewer->mCurrentImage) first = ms(t);
        this_thread::sleep_for(2ms);
    }
    printf("open %zu RAW: first image ready %.0f ms, all rows present %.0f ms\n", want, first, ms(t));
    if (getenv("OPEN_ONLY")) { this_thread::sleep_for(700ms); viewer->draw_contents(); fflush(stdout); _exit(0); }
    mustStayHidden();
    int fw, fh; glfwGetFramebufferSize(viewer->glfw_window(), &fw, &fh);
    this_thread::sleep_for(1500ms);
    vector<double> pan, firstFrame, cpu;
    viewer->mImageCanvas->fitImageToScreen(*viewer->mCurrentImage);
    for (int i = 0; i < 60; ++i) {
        viewer->mImageCanvas->translate({1.0f, 0.0f});
        nanogui::metal_sync();
        t = Clock::now(); viewer->draw_all(); cpu.push_back(ms(t)); nanogui::metal_sync(); pan.push_back(ms(t));
        if (ms(t) > 900) { printf("  drawable wait timed out, frame numbers not usable\n"); break; }
    }
    printf("framebuffer %dx%d\n", fw, fh);
    report("pan frame, CPU part", cpu); report("pan frame, CPU + GPU", pan);
    for (int i = 0; i < 8; ++i) {
        auto img = viewer->mImages[(i * 3 + 1) % viewer->mImages.size()];
        if (!img->pixelsResident()) continue;
        img->clearTextures(); viewer->selectImage(img); nanogui::metal_sync();
        t = Clock::now(); viewer->draw_all(); nanogui::metal_sync(); firstFrame.push_back(ms(t));
    }
    if (!firstFrame.empty()) report("first frame of a decoded image (upload + mips + draw)", firstFrame);
    mustStayHidden(); fflush(stdout); _exit(0);
}
