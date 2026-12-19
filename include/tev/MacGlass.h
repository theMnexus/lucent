// Lucent: macOS translucent ("glass") window backdrop.
#pragma once

struct GLFWwindow;

namespace tev {

// Makes the window and its Metal layer transparent and puts a system blur view behind the content. Pixels the UI draws with alpha < 1
// show the blurred desktop through. Main thread only. No-op on other platforms.
void enableGlassBackdrop(GLFWwindow* window);

} // namespace tev
