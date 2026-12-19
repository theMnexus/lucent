// Lucent: macOS translucent ("glass") window backdrop.
#include <tev/MacGlass.h>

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
        content.layer.opaque = NO;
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

} // namespace tev
