// Does grouping from embedded previews give the same groups as grouping from full decodes? Usage: group-check <file...>
#import "SessionInternal.h"
#include <tev/ThreadPool.h>
#include <tinylogger/tinylogger.h>
#include <cstdio>
using namespace std; using namespace tev;
optional<ImageSignature> previewSignature(const string& path);
int main(int argc, char** argv) {
    tlog::Logger::global()->hideSeverity(tlog::ESeverity::Info); tlog::Logger::global()->hideSeverity(tlog::ESeverity::Success); tlog::Logger::global()->hideSeverity(tlog::ESeverity::Warning);
    vector<ImageSignature> full, preview; double worst = 1; int times = 0; ImageLoaderSettings settings;
    for (int i = 1; i < argc; ++i) @autoreleasepool {
        auto images = tryLoadImage(1, fs::path{argv[i]}, "", settings, true).get(); const auto p = previewSignature(argv[i]);
        if (!images || !p) { printf("cannot read %s\n", argv[i]); return 1; }
        full.push_back(computeSignature(*images->front())); preview.push_back(*p);
        auto a = full.back(), b = preview.back(); times += a.captureTime == b.captureTime; a.captureTime = b.captureTime = nullopt; worst = min(worst, (double)similarity(a, b));
    }
    const auto a = groupSimilar(full), b = groupSimilar(preview); size_t together = 0, same = 0, split = 0, joined = 0;
    for (size_t i = 0; i < a.size(); ++i) for (size_t j = i + 1; j < a.size(); ++j) { const bool x = a[i] == a[j], y = b[i] == b[j]; together += x || y; same += x && y; split += x && !y; joined += y && !x; }
    printf("%zu files: %zu groups from full decodes, %zu from previews; pairs together in both %zu of %zu (previews split %zu, joined %zu); capture times equal %d; lowest similarity of the two signatures of one file %.3f\n",
        a.size(), ranges::max(a) + 1, ranges::max(b) + 1, same, together, split, joined, times, worst);
    fflush(stdout); _exit(0);
}
