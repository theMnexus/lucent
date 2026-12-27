/*
 * tev -- the EDR viewer
 *
 * Copyright (C) 2025 Thomas Müller <contact@tom94.net>
 *
 * This program is free software: you can redistribute it and/or modify
 * it under the terms of the GNU General Public License as published by
 * the Free Software Foundation, version 3.
 *
 * This program is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
 * GNU General Public License for more details.
 *
 * You should have received a copy of the GNU General Public License
 * along with this program.  If not, see <http://www.gnu.org/licenses/>.
 */

// Lucent: layout self-check for the right-hand info panel. Builds the panel inside a hidden nanogui window (never shown, no menu bar, no
// Dock icon), fills it with real metadata dumped by exiftool plus synthetic worst cases, runs the real layout pass and checks every row.
// Usage: info-panel-test [metadata.tsv ...]   (tsv lines: group<TAB>key<TAB>value)

#include <tev/ImageInfoPanel.h>

#include <nanogui/label.h>
#include <nanogui/screen.h>

#include <GLFW/glfw3.h>

// nanogui expects the stb_image implementation from the app (tev compiles it in StbiImageLoader.cpp).
#define STB_IMAGE_IMPLEMENTATION
#include <stb_image.h>

#include <climits>
#include <cstdio>
#include <fstream>
#include <map>

using namespace nanogui;
using namespace std;

namespace tev {
// setImage() needs this from Common.cpp; the test only uses setContent().
string toString(const fs::path& path) { return path.string(); }
} // namespace tev

using namespace tev;

static int failures = 0;
#define CHECK(cond, ...)                                    \
    do {                                                    \
        if (!(cond)) {                                      \
            ++failures;                                     \
            if (failures <= 25) {                           \
                fprintf(stderr, "FAIL %s: ", #cond);        \
                fprintf(stderr, __VA_ARGS__);               \
                fprintf(stderr, "\n");                      \
            }                                               \
        }                                                   \
    } while (0)

static vector<AttributeNode> loadTsv(const char* path) {
    map<string, AttributeNode> groups;
    vector<string> order;
    ifstream in{path};
    string line;
    while (getline(in, line)) {
        const auto a = line.find('\t'), b = line.find('\t', a + 1);
        if (a == string::npos || b == string::npos) {
            continue;
        }
        const string group = line.substr(0, a);
        if (!groups.contains(group)) {
            order.push_back(group);
            groups[group].name = group;
        }
        groups[group].children.push_back({line.substr(a + 1, b - a - 1), line.substr(b + 1), "", {}});
    }

    AttributeNode tab{"EXIF (exiftool)", "", "", {}};
    for (const auto& g : order) {
        tab.children.push_back(groups[g]);
    }
    return {tab};
}

static vector<AttributeNode> worstCases() {
    AttributeNode tab{"Worst cases", "", "", {}};
    AttributeNode section{"Long and odd values", "", "", {}};
    section.children.push_back({"Unbroken", string(400, 'A'), "", {}});
    section.children.push_back({"Path", "/Volumes/Photos/Archive-01/some/very/long/folder/name/without/spaces/DSC00161_final_v12.ARW", "", {}});
    section.children.push_back({"A very long key name that has to wrap in the key column", "short", "", {}});
    section.children.push_back({"Empty value", "", "", {}});
    section.children.push_back({"", "Empty key", "", {}});
    section.children.push_back({"Tiếng Việt", "Ảnh chụp lúc hoàng hôn, độ phơi sáng +0,40 EV, ống kính góc rộng", "", {}});
    section.children.push_back({"Multi line", "line one\nline two\nline three", "", {}});

    // 15 levels deep, to check that indentation stops and the key column stays readable.
    AttributeNode deep{"Level 0", "v0", "", {}};
    AttributeNode* cur = &deep;
    for (int i = 1; i < 15; ++i) {
        cur->children.push_back({fmt::format("Level {}", i), fmt::format("value at depth {}", i), "", {}});
        cur = &cur->children.back();
    }
    section.children.push_back(deep);

    AttributeNode group{"Group without value", "", "", {}};
    group.children.push_back({"Child", "1", "", {}});
    section.children.push_back(group);

    tab.children.push_back(section);
    return {tab};
}

static void checkLayout(ImageInfoPanel* panel, const char* what) {
    const int panelLeft = panel->absolute_position().x();
    const int contentRight = panelLeft + ImageInfoPanel::WIDTH - 12; // scrollbar strip
    const auto& kids = panel->content()->children();
    CHECK(!kids.empty(), "%s: no rows", what);

    int prevBottom = INT_MIN, rows = 0, labels = 0; // content may be scrolled, so the first row can sit above the panel
    for (Widget* w : kids) {
        const int top = w->absolute_position().y();
        CHECK(top >= prevBottom, "%s: widget at y=%d overlaps previous bottom %d", what, top, prevBottom);
        prevBottom = top + w->height();
        CHECK(w->height() >= 0, "%s: negative height", what);

        const bool isRow = w->child_count() > 0;
        rows += isRow;
        const vector<Widget*> parts = isRow ? w->children() : vector<Widget*>{w};
        int prevRight = -1;
        for (Widget* part : parts) {
            const int left = part->absolute_position().x(), right = left + part->width();
            CHECK(left >= panelLeft, "%s: part starts left of panel (%d < %d)", what, left, panelLeft);
            CHECK(right <= contentRight, "%s: part ends at %d, past content edge %d", what, right, contentRight);
            CHECK(left >= prevRight, "%s: parts overlap in a row (%d < %d)", what, left, prevRight);
            prevRight = right;
            if (auto* l = dynamic_cast<Label*>(part); l && !l->caption().empty() && l->caption() != " ") {
                const string cap{l->caption()};
                ++labels;
                CHECK(l->width() >= 60, "%s: label '%.30s' only %d px wide", what, cap.c_str(), l->width());
                CHECK(l->height() >= 10, "%s: label '%.30s' only %d px tall (text cut)", what, cap.c_str(), l->height());
                CHECK(part->height() <= w->height(), "%s: label taller than its row", what);
            }
        }
    }

    printf("  %-28s %4zu widgets, %4d rows, %4d labels, content height %5d px\n", what, kids.size(), rows, labels, prevBottom - kids.front()->absolute_position().y());
}

int main(int argc, char** argv) {
    glfwInitHint(GLFW_COCOA_MENUBAR, GLFW_FALSE); // stay a background process: no menu bar, no Dock icon
    nanogui::init(false);
    {
        nanogui::ref<Screen> screen = new Screen{Vector2i{1200, 800}, "info-panel-test", true}; // created hidden; never shown
        CHECK(!screen->visible(), "test window must stay hidden");

        auto* panel = new ImageInfoPanel{screen};
        panel->set_position({1200 - ImageInfoPanel::WIDTH, 0});
        panel->setPanelHeight(800);

        const vector<pair<string, string>> general{
            {"Dimensions", "7008 x 4672 px"},
            {"File size", "60.3 MB (63228416 bytes)"},
            {"Folder", "/Volumes/Photos/Archive-01/shoot-2026-05-14-evening-twilight/01-RAW-Photos"},
        };

        const auto run = [&](const char* what, const string& title, const vector<AttributeNode>& attrs) {
            panel->setContent(title, general, attrs);
            screen->perform_layout();
            checkLayout(panel, what);
        };

        run("empty attributes", "empty.png", {});
        run("worst cases", string(200, 'N') + ".ARW", worstCases());
        for (int i = 1; i < argc; ++i) {
            run(argv[i], fs::path{argv[i]}.filename().string(), loadTsv(argv[i]));
        }

        // Scrolling: content is taller than the panel, the scroll position survives a rebuild (switching images).
        run("before scroll", "a", worstCases());
        panel->scrollPanel()->set_scroll(0.5f);
        panel->setContent("b", general, worstCases());
        screen->perform_layout();
        CHECK(panel->scrollPanel()->scroll() > 0.4f && panel->scrollPanel()->scroll() < 0.6f, "scroll lost on rebuild: %f", panel->scrollPanel()->scroll());

        // Rebuilding many times (fast image switching) must not leak or crash.
        for (int i = 0; i < 300; ++i) {
            panel->setContent("x", general, (i % 2) ? worstCases() : vector<AttributeNode>{});
        }
        screen->perform_layout();
        checkLayout(panel, "after 300 rebuilds");

        CHECK(!screen->visible(), "test window became visible");
    }
    nanogui::shutdown();

    printf(failures ? "info-panel-test: %d FAILED checks\n" : "info-panel-test: all checks passed\n", failures);
    return failures ? 1 : 0;
}
