// Command line, conversion mode, stdin and IPC. Flags and conversion are taken from ../src/main.cpp (tev, Copyright (C) 2025 Thomas Müller). GPLv3.
#import "SessionInternal.h"
#include <tev/BackgroundImagesLoader.h>
#include <tev/Common.h>
#include <tev/ThreadPool.h>
#include <tev/imageio/ImageSaver.h>

#include <ImfThreading.h>
#include <args.hxx>
#include <xsimd/xsimd.hpp>

#include <iostream>

using namespace args;
using namespace std;
using namespace tev;

// The trial app has its own port, so it never answers for the installed Lucent (14258) or tev (14158).
static const string DEFAULT_HOST = "127.0.0.1:14268";

struct ConversionState { unordered_set<fs::path> writtenPaths; size_t next = 0; }; // over all batches

static void convertTo(
    const string& targetPathPattern,
    const shared_ptr<BackgroundImagesLoader>& imagesLoader,
    EMetric metric,
    const nanogui::Color& bg,
    ETonemap tonemap,
    float gamma,
    float exposure,
    float offset,
    ConversionState& state
) {
    const int priority = numeric_limits<int>::max() - 1;
    auto& writtenPaths = state.writtenPaths;

    vector<Task<void>> saveTasks;
    for (size_t& idx = state.next; const auto imageAddition = imagesLoader->tryPop(); ++idx) {
        if (!imageAddition->images) {
            tlog::error("Image load failed, cannot convert");
            continue;
        }

        if (imageAddition->images->empty()) {
            tlog::error("Image addition is empty, cannot convert");
            continue;
        }

        // TODO: support saving images with multiple frames (if output format permits). Currently only the first frame is saved.
        const auto& image = imageAddition->images->front();
        if (image->channelGroups().empty()) {
            tlog::error("Image {} has no channel groups, cannot convert", image->path());
            continue;
        }

        const auto path = toPath(substituteCurly(targetPathPattern, [&](string_view placeholder) {
            const auto parts = split(placeholder, ":");
            const auto fmt = parts[0];
            if (fmt == "file" && parts.size() == 1) {
                return toString(image->path().stem());
            } else if (fmt == "dir" && parts.size() == 1) {
                return toString(image->path().parent_path());
            } else if (fmt == "ext" && parts.size() == 1) {
                return toString(image->path().extension());
            } else if (fmt == "idx" && parts.size() == 1) {
                return fmt::format("{}", idx);
            } else if (fmt == "idx" && parts.size() == 2) {
                return fmt::format(fmt::runtime(fmt::format("{{:{}}}", parts[1])), idx);
            } else {
                throw runtime_error{fmt::format("Invalid placeholder '{{{}}}'", placeholder)};
            }
        }));

        if (writtenPaths.find(path) != writtenPaths.end()) {
            tlog::info("Skipping conversion of {} to {} as this path was already written to", image->path(), path);
            continue;
        }

        writtenPaths.insert(path);
        if (path == image->path()) {
            tlog::info("Skipping conversion of {} to itself", image->path());
            continue;
        }

        saveTasks.emplace_back(
            ThreadPool::global().enqueueCoroutine(
                [image, path, metric, bg, tonemap, gamma, exposure, offset]() -> Task<void> {
                    try {
                        const auto saveStart = chrono::steady_clock::now();

                        // TODO: support saving images with multiple channel groups (if output format permits). Currently only RGBA.
                        const auto cg = image->channelGroups().front().name;
                        const auto window = image->toImageCoords(Box2i{{0, 0}, image->displayWindow().size()});
                        co_await image->save(
                            path, nullptr, window, cg, metric, EChannelMask::All, bg, tonemap, gamma, exposure, offset, priority
                        );

                        const auto saveElapsedSeconds = chrono::duration<double>{chrono::steady_clock::now() - saveStart}.count();
                        tlog::success("Converted {} to {} after {:.3f} seconds", image->path(), path, saveElapsedSeconds);
                    } catch (const ImageSaveError& e) { tlog::error("Could not convert {} to {}: {}", image->path(), path, e.what()); }
                },
                priority
            )
        );
    }

    waitAll(saveTasks);
}


@implementation LCSession (CommandLine)

// Runs on the IPC thread. Decoding for CreateImage happens here, everything that touches the list on the main thread, in the order of the packets.
- (void)handlePacket:(const IpcPacket&)packet {
    __weak LCSession* weak = self;
    switch (packet.type()) {
        case IpcPacket::OpenImage:
        case IpcPacket::OpenImageV2: {
            const auto info = packet.interpretAsOpenImage();
            auto found = make_shared<lucent::Found>(); // folders are read here, on the IPC thread
            lucent::find(ensureUtf8(info.imagePath), ensureUtf8(info.channelSelector), _recursive, *found);
            onMain([weak, found, focus = info.grabFocus] { [weak addFound:std::move(*found) select:focus last:NO]; });
            break;
        }
        case IpcPacket::ReloadImage: {
            const auto info = packet.interpretAsReloadImage();
            onMain([weak, info] {
                LCSession* s = weak;
                LCImage* image = [s imageNamed:ensureUtf8(info.imageName)];
                if (!image) return;
                [s reloadImage:image];
                if (info.grabFocus) { [s selectImage:image]; [s changed:LCChangeFocus]; }
            });
            break;
        }
        case IpcPacket::CloseImage: {
            const auto info = packet.interpretAsCloseImage();
            onMain([weak, info] { LCSession* s = weak; [s closeImage:[s imageNamed:ensureUtf8(info.imageName)]]; });
            break;
        }
        case IpcPacket::UpdateImage:
        case IpcPacket::UpdateImageV2:
        case IpcPacket::UpdateImageV3: {
            const auto info = packet.interpretAsUpdateImage();
            onMain([weak, info] {
                LCSession* s = weak;
                if (!s) return;
                LCImage* image = [s imageNamed:ensureUtf8(info.imageName)];
                if (!image) { tlog::warning("Image {} could not be updated, because it does not exist.", info.imageName); return; }
                const Box2i bounds = {{info.x, info.y}, {info.x + info.width, info.y + info.height}};
                for (int i = 0; i < info.nChannels; ++i) [s updateImage:image channel:info.channelNames[i] bounds:bounds data:info.imageData[i] select:info.grabFocus];
            });
            break;
        }
        case IpcPacket::CreateImage: {
            const auto info = packet.interpretAsCreateImage();
            ostringstream oss;
            oss << "empty" << " " << info.width << " " << info.height << " " << info.nChannels << " ";
            // Lengths before the names, so that names may contain any character.
            for (int i = 0; i < info.nChannels; ++i) oss << info.channelNames[i].length() << info.channelNames[i];
            istringstream stream{std::move(oss).str()};
            const auto images = tryLoadImage(toPath(info.imageName), stream, "", _loaderSettings, _groupChannels).get();
            if (!images || images->empty()) break;
            onMain([weak, info, image = images->front()] { [weak replaceImageNamed:ensureUtf8(info.imageName) with:image select:info.grabFocus]; });
            break;
        }
        case IpcPacket::VectorGraphics: {
            const auto info = packet.interpretAsVectorGraphics();
            onMain([weak, info] {
                LCSession* s = weak;
                LCImage* image = [s imageNamed:ensureUtf8(info.imageName)];
                if (!image) { tlog::warning("Vector graphics of image {} could not be updated, because it does not exist.", info.imageName); return; }
                if (!image->image || [s isBeingRead:image]) { // drawn as soon as the file is read; on what is there now as well
                    image->pendingUpdates.push_back([weak, image, info] { image->image->updateVectorGraphics(info.append, info.commands); [weak changed:LCChangeGraphics]; });
                    if (!image->image) { [s needPixels:image]; return; }
                }
                image->image->updateVectorGraphics(info.append, info.commands);
                if (info.grabFocus) [s selectImage:image];
                [s changed:LCChangeGraphics];
            });
            break;
        }
        default: throw runtime_error{fmt::format("Invalid IPC packet type {}", (int)packet.type())};
    }
}

- (void)startIpc:(shared_ptr<Ipc>)ipc {
    _ipc = ipc;
    LCSession* __unsafe_unretained session = self; // the thread is joined in shutdown, before the session can go away
    _ipcThread = thread{[ipc, session] {
        pthread_set_qos_class_self_np(QOS_CLASS_UTILITY, 0);
        auto lastPacket = chrono::steady_clock::now() - 1h;
        try {
            while (!shuttingDown()) {
                // The first instance may have been closed: take over, but do not hammer the system.
                if (!ipc->isPrimaryInstance() && !ipc->attemptToBecomePrimaryInstance()) { this_thread::sleep_for(1s); continue; }
                ipc->receiveFromSecondaryInstance([&](const IpcPacket& packet) {
                    lastPacket = chrono::steady_clock::now();
                    try { @autoreleasepool { [session handlePacket:packet]; } } catch (const exception& e) { tlog::warning("Malformed IPC packet: {}", e.what()); }
                });
                // Quick while a client is talking, otherwise rare wake-ups to save power.
                this_thread::sleep_for(chrono::steady_clock::now() - lastPacket < 2s ? 5ms : 250ms);
            }
        } catch (const exception& e) { tlog::warning("Uncaught exception in IPC thread: {}", e.what()); }
    }};
}

- (void)startStdin {
    __weak LCSession* weak = self;
    thread{[weak] { // detached: a blocking read cannot be interrupted; it ends with the input or the process
        string selector;
        for (string line; !shuttingDown() && getline(cin, line);) {
            string file = ensureUtf8(line);
            if (file.empty()) continue;
            if (file[0] == ':') { selector = file.substr(1); continue; }
            onMain([weak, file, selector] { [weak openPath:ns(file) channelSelector:ns(selector) select:NO]; });
        }
    }}.detach();
}

+ (instancetype)sessionWithArguments:(NSArray<NSString*>*)list device:(id<MTLDevice>)device options:(LCLaunchOptions**)optionsOut exitCode:(int*)exitCode {
    vector<string> arguments;
    for (NSString* a in list) if (![a hasPrefix:@"-psn"]) arguments.push_back(ensureUtf8(str(a)));
    *exitCode = 0;
    *optionsOut = nil;
    const auto end = [&](int code) -> LCSession* { *exitCode = code; return nil; };

    static const string TEV_STRING = "Lucent 2, an image viewer based on tev";
    static const string VERSION_STRING = fmt::format("version: 2.0.0, based on tev " TEV_VERSION " ({})", xsimd::default_arch::name());
    static const string COPYRIGHT_STRING = "copyright: (C) 2017-2026 Thomas Müller <tom94.net>";
    static const string SOURCE_STRING = "source: https://github.com/theMnexus/lucent, https://tom94.net/tev";
    static const string LICENSE_STRING = "license: GPLv3";
    static const string DESCRIPTION_STRING = "High dynamic range (HDR) image viewer for people who care about colors";

    static const string HELP_STRING =
        join(vector{TEV_STRING, DESCRIPTION_STRING, VERSION_STRING, COPYRIGHT_STRING, SOURCE_STRING, LICENSE_STRING}, "\n");

    ArgumentParser parser{HELP_STRING};

    Flag autoFitFlag{
        parser,
        "AUTO FIT",
        "Automatically fit selected images to tev's window size.",
        {"auto-fit"},
    };

    ValueFlag<string> backgroundColorFlag{
        parser,
        "COLOR",
        "The background color to blend images against. "
        "Specify as sRGB hex code (#RGB, #RGBA, #RRGGBB, or #RRGGBBAA) or as linear comma-separated RGB(A) values (e.g. 0.5,0.5,0.5 or 0.5,0.5,0.5,1). "
        "Alpha is straight. "
        "Default is transparent, i.e. #00000000",
        {"bg", "background-color"},
    };

    Flag channelGroupingFlagOff{
        parser,
        "NO CHANNEL GROUPING",
        "Do not group channels into channel groups.",
        {"no-channel-grouping"},
    };

    ValueFlag<string> convertToFlag{
        parser,
        "PATH",
        "Run tev in conversion mode without opening a window. "
        "In this mode, tev will convert all supplied images to the file extension of PATH. "
        "Supported formats are bmp, exr, hdr, jpg, jxl, png, tga. "
        "PATH may contain special placeholders:\n"
        "{file}: the original filename without directory or extension\n"
        "{dir}: the original file's directory\n"
        "{ext}: the original file's extension\n"
        "{idx:format}: the index of the image in the list of supplied images, formatted according to 'format' (e.g. 03 for zero-padded three digits)\n"
        "\nExamples:\n"
        "tev --convert-to {dir}/{file}_converted.png image1.exr image2.hdr\n"
        "tev --convert-to /output/directory/{file}.jpg image1.exr image2.h\n"
        "tev --convert-to /output/directory/converted_{idx:02}.png image1.exr image2.hdr image3.png\n",
        {'c', "convert-to"},
    };

    Flag dngCameraProfileFlag{
        parser,
        "DNG CAMERA PROFILE",
        "When loading DNG images, apply the embedded camera profile. "
        "Enabling this setting moves the image farther from the raw sensor response and closer to a pleasing image, but potentially at the cost of colorimetric accuracy. "
        "Regardless of this setting, the DNG's embedded color space, linearization, and white balance metadata will always be applied. "
        "Default is off.",
        {"dng-camera-profile"},
    };

    ValueFlag<float> exposureFlag{
        parser,
        "EXPOSURE",
        "Scales the brightness of an image prior to tonemapping by 2^EXPOSURE. Default is 0.",
        {'e', "exposure"},
    };

    ValueFlag<string> filterFlag{
        parser,
        "FILTER",
        "Filter visible images and groups according to a supplied string. "
        "The string must have the format 'image:group'. "
        "Only images whose name contains 'image' and groups whose name contains 'group' will be visible.",
        {'f', "filter"},
    };

    ValueFlag<float> fpsFlag{
        parser,
        "FPS",
        "Accepted for old scripts. Lucent 2 does not play images as a video.",
        {"fps"},
    };

    ValueFlag<string> gainmapHeadroomFlag{
        parser,
        "HEADROOM",
        "Headroom to use when applying gainmaps in stops. I.e. for a given value of HEADROOM, the maximum brightness in the image's native color space after applying gainmaps will "
        "be 2^HEADROOM or the gainmap's maximum headroom, whichever is smaller. Default is 'inf', always resulting in the gainmap's maximum headroom (maximum HDR). "
        "This flag can also be set to a percentage of the the gainmap's maximum headroom (stops), e.g. '0%' to skip applying gainmaps altogether and '100%' to always apply gainmaps fully."
        "Note that for images with HDR->SDR gainmaps (typically JPEG XL) the percentage indicates how much darkening (not brightening) is applied, whereas stops always indicate brightening.",
        {"gainmap-headroom"},
    };

    ValueFlag<float> gammaFlag{
        parser,
        "GAMMA",
        "The exponent used when TONEMAP is 'Gamma'. Default is 2.2.",
        {'g', "gamma"},
    };

    HelpFlag helpFlag{
        parser,
        "HELP",
        "Display this help menu.",
        {'h', "help"},
    };

    Flag hideUiFlag{
        parser,
        "HIDE UI",
        "Hide the UI on startup.",
        {"hide-ui"},
    };

    ValueFlag<string> hostnameFlag{
        parser,
        "HOSTNAME",
        "The hostname to listen on for IPC communication. "
        "tev can have a distinct primary instance for each unique hostname in use. "
        "Default is " + DEFAULT_HOST,
        {"host", "hostname"},
    };

    Flag ldrFlag{
        parser,
        "LDR",
        "Force low dynamic range (8-bit) display colors.",
        {"ldr"},
    };

    ValueFlag<size_t> maxThreadsFlag{
        parser,
        "MAX THREADS",
        "Maximum number of threads to use for loading and processing images. Default is the number of hardware threads available on the system.",
        {"max-threads"},
    };

    Flag maximizeFlagOn{
        parser,
        "MAXIMIZE",
        "Maximize the window on startup. Default is no maximize.",
        {"max", "maximize"},
    };
    Flag maximizeFlagOff{
        parser,
        "NO MAXIMIZE",
        "Do not maximize the window on startup. Default is no maximize.",
        {"no-max", "no-maximize"},
    };

    ValueFlag<string> metricFlag{
        parser,
        "METRIC",
        "The metric to use when comparing two images. "
        "The available metrics are:\n"
        "E: Error\n"
        "AE: Absolute Error\n"
        "SE: Squared Error\n"
        "RAE: Relative Absolute Error\n"
        "RSE: Relative Squared Error\n"
        "Default is E.",
        {'m', "metric"},
    };

    ValueFlag<string> minFilterFlag{
        parser,
        "MIN FILTER",
        "The filter to use when downsampling (minifying) images.",
        {"min-filter"},
    };
    ValueFlag<string> magFilterFlag{
        parser,
        "MAG FILTER",
        "The filter to use when upsampling (magnifying) images.",
        {"mag-filter"},
    };

    Flag newWindowFlagOn{
        parser,
        "NEW WINDOW",
        "Open a new window of tev, even if one exists already. (Default if no images are supplied.)",
        {'n', "new"},
    };
    Flag newWindowFlagOff{
        parser,
        "NO NEW WINDOW",
        "Do not open a new window if one already exists. (Default if images are supplied.)",
        {"no-new"},
    };

    ValueFlag<float> offsetFlag{
        parser,
        "OFFSET",
        "Add an absolute offset to the image after EXPOSURE has been applied. Default is 0.",
        {'o', "offset"},
    };

    Flag playFlag{
        parser,
        "PLAY",
        "Accepted for old scripts. Lucent 2 does not play images as a video.",
        {'p', "play"},
    };

    ValueFlag<string> sizeFlag{
        parser,
        "SIZE",
        "Initial size of the tev window as <width>x<height>. "
        "Default is the last size, at first 1200x800.",
        {"size"},
    };

    ValueFlag<string> tonemapFlag{
        parser,
        "TONEMAP",
        "The tonemap to use. Available options are:\n"
        "None: No tone mapping\n"
        "FC: False Color\n"
        "PN: Positive=Green, Negative=Red\n"
        "Default is Gamma.",
        {'t', "tonemap"},
    };

    Flag recursiveFlag{
        parser,
        "RECURSIVE",
        "Recursively traverse directories when loading images from them.",
        {'r', "recursive"},
    };

    Flag resizeWindowToFitFlagOn{
        parser,
        "RESIZE TO FIT",
        "Resize the window to fit the image(s) on startup. Default is not to resize; the picture is fitted into the window instead.",
        {"resize-window"},
    };
    Flag resizeWindowToFitFlagOff{
        parser,
        "NO RESIZE TO FIT",
        "Do not resize the window to fit the image(s) on startup. Default is not to resize; the picture is fitted into the window instead.",
        {"no-resize-window"},
    };

    Flag verboseFlag{
        parser,
        "VERBOSE",
        "Verbose log output.",
        {'v', "verbose"},
    };

    Flag versionFlag{
        parser,
        "VERSION",
        "Display the version of tev.",
        {"version"},
    };

    Flag watchFlag{
        parser,
        "WATCH",
        "Watch image files and directories for changes and automatically reload them.",
        {'w', "watch"},
    };

    ValueFlag<string> whiteLevelFlag{
        parser,
        "WHITE LEVEL",
        "Override the system's display white level in nits (cd/m²). "
        "Also known as \"reference white\" or \"paper white\". "
        "Only possible on HDR systems with absolute brightness capability. "
        "You can also set the white level to 'image' to use the image's metadata white level if available.",
        {"wl", "white-level"},
    };

    PositionalList<string> imageFiles{
        parser,
        "images",
        "The image files to be opened by tev. "
        "If an argument starting with a ':' is encountered, "
        "then this argument is not treated as an image file "
        "but as a comma-separated channel selector. Until the next channel "
        "selector is encountered only channels containing "
        "elements from the current selector will be loaded. This is "
        "especially useful for selectively loading a specific "
        "part of a multi-part EXR file.",
    };


    try {
        parser.Prog(arguments.front());
        parser.ParseArgs(begin(arguments) + 1, std::end(arguments));
    } catch (const Help&) {
        cout << parser;
        return end(0);
    } catch (const ParseError& e) {
        cerr << fmt::format("{}\nUsage: {} --help\n", e.what(), arguments.front());
        return end(-1);
    } catch (const ValidationError& e) {
        cerr << fmt::format("{}\nUsage: {} --help\n", e.what(), arguments.front());
        return end(-2);
    }

    if (verboseFlag) tlog::Logger::global()->showSeverity(tlog::ESeverity::Debug);
    if (versionFlag) { tlog::none(HELP_STRING); return end(0); }
    if (newWindowFlagOn && newWindowFlagOff) { tlog::error("Ambiguous '--new' arguments."); return end(-3); }

    const size_t maxThreads = maxThreadsFlag ? get(maxThreadsFlag) : (size_t)lucent::workerThreads();
    if (const size_t n = ThreadPool::global().numThreads(); n > maxThreads) ThreadPool::global().shutdownThreads(std::min(n - maxThreads, n - 1));

    // No image given: the user most likely wants a new window.
    const bool newWindow = (!imageFiles && !newWindowFlagOff) || newWindowFlagOn;
    const auto ipc = convertToFlag ? nullptr : make_shared<Ipc>(hostnameFlag ? get(hostnameFlag) : DEFAULT_HOST);

    if (ipc && !ipc->isPrimaryInstance() && !newWindow) {
        string selector;
        bool first = true;
        for (const auto& file : get(imageFiles)) {
            if (!file.empty() && file[0] == ':') { selector = file.substr(1); continue; }
            const fs::path path = toPath(file);
            if (!fs::exists(path)) { tlog::error("Image {} does not exist.", path); continue; }
            try {
                IpcPacket packet;
                packet.setOpenImage(toString(fs::canonical(path)), selector, first); // select the first one
                first = false;
                ipc->sendToPrimaryInstance(packet);
            } catch (const runtime_error& e) { tlog::error("Unexpected error {}: {}", path, e.what()); }
        }
        return end(0);
    }

    ImageLoaderSettings settings;
    settings.dngApplyCameraProfile = dngCameraProfileFlag;
    if (gainmapHeadroomFlag) {
        try { settings.gainmapHeadroom = GainmapHeadroom{get(gainmapHeadroomFlag)}; } catch (const runtime_error& e) {
            tlog::error("Invalid gainmap headroom '{}': {}", get(gainmapHeadroomFlag), e.what());
            return end(-6);
        }
    }

    if (convertToFlag) {
        lucent::setBatchMode(true);
        Imf::setGlobalThreadCount((int)maxThreads);
        const auto loader = make_shared<BackgroundImagesLoader>();
        loader->setRecursiveDirectories(recursiveFlag);
        loader->setGroupChannels(!channelGroupingFlagOff);
        loader->imageLoaderSettings() = settings;
        tlog::info("Running in conversion mode. No window will be opened.");
        const EMetric metric = metricFlag ? toMetric(get(metricFlag)) : EMetric::Error;
        const nanogui::Color bg = backgroundColorFlag ? parseColor(get(backgroundColorFlag)) : nanogui::Color{0, 0, 0, 0};
        const ETonemap tonemap = tonemapFlag ? toTonemap(get(tonemapFlag)) : ETonemap::None;
        // A few files at a time: decoding everything first, as the old app did, needs memory for all of them at once.
        ConversionState state;
        const auto start = chrono::steady_clock::now();
        const auto flush = [&] {
            while (loader->hasPendingLoads()) this_thread::sleep_for(1ms);
            convertTo(get(convertToFlag), loader, metric, bg, tonemap, gammaFlag ? get(gammaFlag) : 2.2f, exposureFlag ? get(exposureFlag) : 0.0f, offsetFlag ? get(offsetFlag) : 0.0f, state);
        };
        constexpr size_t BATCH = 4;
        size_t waiting = 0;
        string selector;
        const auto add = [&](const fs::path& file) {
            loader->enqueue(file, selector, false);
            if (++waiting == BATCH) { flush(); waiting = 0; }
        };
        for (const auto& file : get(imageFiles)) {
            if (!file.empty() && file[0] == ':') { selector = file.substr(1); continue; }
            const auto path = toPath(file);
            if (!fs::is_directory(path)) { add(path); continue; }
            vector<fs::path> entries; // same files and order as BackgroundImagesLoader
            lucent::eachFile(recursiveFlag, fs::canonical(path), [&](const auto& entry) { if (!entry.is_directory()) entries.push_back(entry.path()); return true; });
            ranges::sort(entries, [](const auto& a, const auto& b) { return naturalCompare(a.string(), b.string()); });
            for (const auto& e : entries) add(e);
        }
        flush();
        if (!state.writtenPaths.empty()) tlog::success("Converted {} images in {:.3f} seconds.", state.writtenPaths.size(), chrono::duration<double>{chrono::steady_clock::now() - start}.count());
        ThreadPool::global().waitUntilFinished();
        return end(0);
    }

    if (maximizeFlagOn && maximizeFlagOff) { tlog::error("Ambiguous '--maximize' arguments."); return end(-3); }
    if (resizeWindowToFitFlagOn && resizeWindowToFitFlagOff) { tlog::error("Ambiguous '--resize-window' arguments."); return end(-3); }

    LCLaunchOptions* options = [[LCLaunchOptions alloc] init];
    options->_maximize = maximizeFlagOn;
    options->_hideUi = hideUiFlag;
    options->_lowDynamicRange = ldrFlag;
    options->_resizeWindowToFit = resizeWindowToFitFlagOn;
    options->_play = playFlag;
    if (sizeFlag) {
        const auto parts = split(get(sizeFlag), "x");
        int w = 0, h = 0;
        if (parts.size() != 2 || !fromChars(parts[0], w) || !fromChars(parts[1], h)) {
            tlog::error("Invalid size specification '{}'. Must be of the form <width>x<height>.", get(sizeFlag));
            return end(-4);
        }
        if (w <= 0 || h <= 0) { tlog::error("Invalid size specification '{}'. Width and height must be positive.", get(sizeFlag)); return end(-4); }
        options->_windowSize = CGSizeMake(w, h);
        options->_hasWindowSize = YES;
    }

    LCSession* s = [[LCSession alloc] initForTestingWithDevice:device];
    s->_loaderSettings = settings;
    s->_groupChannels = !channelGroupingFlagOff;
    s->_recursive = recursiveFlag;
    s.autoFit = autoFitFlag;
    s.resizesWindowOnLoad = options->_resizeWindowToFit;
    if (backgroundColorFlag) { const auto c = parseColor(get(backgroundColorFlag)); [s setBackgroundRed:c.r() green:c.g() blue:c.b() alpha:c.a()]; }
    if (exposureFlag) s.exposure = get(exposureFlag);
    if (filterFlag) s.filter = ns(get(filterFlag));
    if (fpsFlag) s.framesPerSecond = get(fpsFlag);
    if (gammaFlag) s.gamma = get(gammaFlag);
    if (metricFlag) s.metric = (LCMetric)toMetric(get(metricFlag));
    if (minFilterFlag) s.minFilter = (LCInterpolation)toInterpolationMode(get(minFilterFlag));
    if (magFilterFlag) s.magFilter = (LCInterpolation)toInterpolationMode(get(magFilterFlag));
    if (offsetFlag) s.offset = get(offsetFlag);
    if (tonemapFlag) s.tonemap = (LCTonemap)toTonemap(get(tonemapFlag));
    if (watchFlag) s.watchesFiles = YES;
    if (whiteLevelFlag) {
        const string value = get(whiteLevelFlag);
        if (toLower(value) == "image") s.whiteLevelSetting = LCWhiteLevelImage;
        else if (float level; fromChars(value, level)) { s.whiteLevelSetting = LCWhiteLevelCustom; s.customWhiteLevel = level; }
        else { tlog::error("Invalid white level value '{}'. Must be a float or 'image'.", value); return end(-5); }
    }

    lucent::Found found;
    string selector;
    for (const auto& file : get(imageFiles)) {
        if (!file.empty() && file[0] == ':') { selector = file.substr(1); continue; }
        lucent::find(file, selector, recursiveFlag, found);
    }
    [s addFound:std::move(found) select:NO last:NO];
    if (playFlag) s.playing = YES;
    if (ipc) [s startIpc:ipc];
    [s startStdin];
    *optionsOut = options;
    return s;
}
@end
