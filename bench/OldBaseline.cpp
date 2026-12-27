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
int main(int argc, char** argv) {
    tlog::Logger::global()->hideSeverity(tlog::ESeverity::Info); tlog::Logger::global()->hideSeverity(tlog::ESeverity::Success);
    glfwInitHint(GLFW_COCOA_MENUBAR, GLFW_FALSE);
    nanogui::init(true);
    {
        auto loader = make_shared<BackgroundImagesLoader>();
        nanogui::ref<ImageViewer> viewer = new ImageViewer{{1600, 1000}, loader, weak_ptr<Ipc>{}, false, true, true};
        gViewer = viewer.get();
        viewer->setResizeWindowToFitImageOnLoad(false);
        mustStayHidden();
        const ImageLoaderSettings settings;
        for (int i = 2; i < argc; ++i) {
            vector<double> decode, tex;
            nanogui::Vector2i size{0, 0};
            for (int k = 0; k < 3; ++k) {
                auto t = Clock::now();
                auto task = tryLoadImage(fs::path{argv[i]}, "", settings, true);
                auto images = task.get();
                decode.push_back(ms(t));
                if (!images) { printf("  load failed: %s\n", argv[i]); break; }
                auto& img = images->front();
                size = img->size();
                t = Clock::now();
                img->texture(img->channelGroups().front().channels, EInterpolationMode::Trilinear, EInterpolationMode::Nearest);
                tex.push_back(ms(t));
            }
            printf("%s  %dx%d\n", fs::path{argv[i]}.filename().c_str(), size.x(), size.y());
            if (tex.empty()) continue;
            report("decode (worker threads)", decode);
            report("texture prep + upload (main thread, in draw)", tex);
        }
        const int rows = atoi(argv[1]);
        vector<shared_ptr<Image>> all;
        auto t = Clock::now();
        for (int i = 0; i < rows; ++i) {
            istringstream s{"empty 64 64 4 1R1G1B1A"};
            auto task = tryLoadImage(fs::path{fmt::format("/photos/shoot-a/DSC{:05}.ARW", i)}, s, "", settings, true);
            auto images = task.get();
            if (!images) { printf("synthetic image failed: %s\n", images.error().what()); return 1; }
            all.push_back(images->front());
        }
        t = Clock::now();
        for (auto& img : all) viewer->addImage(img, false);
        printf("%d rows: insert all %.0f ms\n", rows, ms(t));
        for (int i = 0; i < 12; ++i) viewer->draw_contents();
        vector<double> select, tick, idle;
        for (int i = 0; i < 60; ++i) {
            t = Clock::now(); viewer->selectImage(all[(i * 7) % rows]); select.push_back(ms(t));
            if (viewer->mCurrentImage != all[(i * 7) % rows]) { printf("selection did not move\n"); _exit(3); }
            t = Clock::now(); viewer->draw_contents(); tick.push_back(ms(t));
            t = Clock::now(); viewer->draw_contents(); idle.push_back(ms(t));
        }
        report("selectImage (main thread)", select);
        report("list filter + layout after select (main thread)", tick);
        report("tick with nothing to do", idle);
        mustStayHidden();
        fflush(stdout);
        _exit(0);
    }
}
