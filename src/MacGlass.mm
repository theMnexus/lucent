// Lucent: macOS translucent ("glass") window backdrop.
#include <tev/MacGlass.h>
#include <tev/ImageViewer.h>

#define GLFW_EXPOSE_NATIVE_COCOA
#include <GLFW/glfw3.h>
#include <GLFW/glfw3native.h>

#import <Cocoa/Cocoa.h>
#import <QuartzCore/CAMetalLayer.h>

namespace tev {

void enableGlassBackdrop(GLFWwindow* window) {
    NSWindow* win = glfwGetCocoaWindow(window);
    if (!win) {
        return;
    }

    win.opaque = NO;
    win.backgroundColor = NSColor.clearColor;
    // The UI is drawn with light text, so the blur must be the dark variant.
    win.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];

    NSView* content = win.contentView;
    if ([content.layer isKindOfClass:[CAMetalLayer class]]) {
        CAMetalLayer* layer = (CAMetalLayer*)content.layer;
        layer.opaque = NO;
        layer.allowsNextDrawableTimeout = YES;
    }

    // The blur goes into the window's frame view, below the GLFW content view, so the content view keeps all input events.
    NSView* frameView = content.superview;
    if (!frameView) {
        return;
    }

    NSView* backdrop = nil;
    if (@available(macOS 26.0, *)) {
        // Liquid Glass. The window corners already clip it, so no corner radius here.
        NSGlassEffectView* glass = [[NSGlassEffectView alloc] initWithFrame:frameView.bounds];
        glass.style = NSGlassEffectViewStyleRegular;
        glass.tintColor = [NSColor colorWithWhite:0.08 alpha:0.35]; // keeps light text readable on bright backgrounds
        backdrop = glass;
    } else {
        NSVisualEffectView* blur = [[NSVisualEffectView alloc] initWithFrame:frameView.bounds];
        blur.material = NSVisualEffectMaterialHUDWindow;
        blur.blendingMode = NSVisualEffectBlendingModeBehindWindow;
        blur.state = NSVisualEffectStateActive;
        backdrop = blur;
    }

    backdrop.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    [frameView addSubview:backdrop positioned:NSWindowBelow relativeTo:content];
}

#if defined(NANOGUI_USE_METAL)
static bool windowCanDraw(GLFWwindow* window) {
    NSWindow* win = glfwGetCocoaWindow(window);
    return !NSApp.hidden && win.visible && !win.miniaturized && (win.occlusionState & NSWindowOcclusionStateVisible);
}

void runMacViewer(ImageViewer& viewer) {
    auto* window = viewer.glfw_window();
    auto* screen = &viewer;
    NSNotificationCenter* center = [NSNotificationCenter defaultCenter];
    id observer = [center addObserverForName:NSWindowDidChangeOcclusionStateNotification
                                      object:glfwGetCocoaWindow(window)
                                       queue:nil
                                  usingBlock:^(NSNotification*) { screen->redraw(); }];
    static GLFWwindowrefreshfun refreshCallback;
    refreshCallback = glfwSetWindowRefreshCallback(window, [](GLFWwindow* win) {
        if (refreshCallback && windowCanDraw(win)) {
            refreshCallback(win);
        }
    });
    const auto cleanup = ScopeGuard{[&] {
        nanogui::leave();
        glfwSetWindowRefreshCallback(window, refreshCallback);
        [center removeObserver:observer];
    }};

    nanogui::set_run_mode(nanogui::RunMode::Lazy);
    while (viewer.visible() && !glfwWindowShouldClose(window) && nanogui::active()) {
        @autoreleasepool {
            const bool canDraw = windowCanDraw(window);
            if (canDraw) {
                viewer.draw_all();
            } else {
                // Drain image additions and UI tasks even when no drawable can be acquired.
                viewer.draw_contents();
            }

            if (!viewer.visible() || glfwWindowShouldClose(window) || !nanogui::active()) {
                break;
            }
            if (nanogui::run_mode() == nanogui::RunMode::Lazy) {
                glfwWaitEvents();
            } else if (canDraw) {
                glfwPollEvents();
            } else {
                glfwWaitEventsTimeout(1.0 / 60.0);
            }
        }
    }
    glfwPollEvents();
}
#endif

} // namespace tev
