// Opens files the way the app does and says when the first image can be drawn. Usage: open-bench <file...>
#import "SessionInternal.h"
#include <tinylogger/tinylogger.h>
#include <chrono>
using namespace std;
int main(int argc, char** argv) {
    @autoreleasepool {
        for (auto l : {tlog::ESeverity::Info, tlog::ESeverity::Success, tlog::ESeverity::Warning}) tlog::Logger::global()->hideSeverity(l);
        LCSession* s = [[LCSession alloc] initForTestingWithDevice:MTLCreateSystemDefaultDevice()];
        NSMutableArray* files = [NSMutableArray array]; for (int i = 1; i < argc; ++i) [files addObject:@(argv[i])];
        const auto t = chrono::steady_clock::now(); const auto ms = [&] { return chrono::duration<double, milli>(chrono::steady_clock::now() - t).count(); };
        const auto until = [&](auto done) { while (!done() && ms() < 60000) [NSRunLoop.mainRunLoop runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.002]]; };
        [s openPaths:files select:NO]; until([&] { return s.visibleRows.count == files.count; }); const double rows = ms(); until([&] { return s.currentImage != nil; }); const double first = ms();
        double quiet = ms(); until([&] { if (s.pendingLoads || s.pendingImage) quiet = ms(); return ms() - quiet > 100; });
        printf("open %d RAW: first image ready %.0f ms, all rows present %.0f ms, all work done %.0f ms\n", argc - 1, first, rows, quiet); fflush(stdout);
        [NSThread sleepForTimeInterval:0.7]; _exit(0);
    }
}
