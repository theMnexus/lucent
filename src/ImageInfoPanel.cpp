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

#include <tev/ImageInfoPanel.h>

#include <nanogui/label.h>
#include <nanogui/layout.h>

#include <filesystem>
#include <system_error>

using namespace nanogui;
using namespace std;

namespace tev {

namespace {

constexpr int MARGIN = 14;
constexpr int SCROLLBAR = 12;
constexpr int CONTENT_WIDTH = ImageInfoPanel::WIDTH - 2 * MARGIN - SCROLLBAR;
constexpr int KEY_WIDTH = 120;
constexpr int GAP = 8;
constexpr int INDENT = 10;
constexpr int MAX_INDENT_LEVELS = 6; // deeper metadata trees stop indenting, so the key column never gets narrower than 60 px
constexpr int FONT_SIZE = 14;

const Color KEY_COLOR{255, 255, 255, 140};
const Color VALUE_COLOR{255, 255, 255, 230};
const Color HEADER_COLOR{255, 255, 255, 245};
const Color SUBHEADER_COLOR{255, 255, 255, 170};

string formatFileSize(uintmax_t bytes) {
    const double mb = bytes / (1024.0 * 1024.0);
    if (mb >= 1.0) {
        return fmt::format("{:.1f} MB ({} bytes)", mb, bytes);
    }

    return fmt::format("{:.1f} KB ({} bytes)", bytes / 1024.0, bytes);
}

} // namespace

ImageInfoPanel::ImageInfoPanel(Widget* parent) : Widget{parent} {
    set_fixed_width(WIDTH);

    mScroll = new VScrollPanel{this};
    mScroll->set_fixed_width(WIDTH);

    mContent = new Widget{mScroll};
    mContent->set_layout(new BoxLayout{Orientation::Vertical, Alignment::Fill, MARGIN, 3});
    mContent->set_fixed_width(WIDTH - SCROLLBAR);
}

void ImageInfoPanel::setPanelHeight(int height) {
    set_fixed_height(height);
    mScroll->set_fixed_height(height);
}

void ImageInfoPanel::addHeader(const string& text, int fontSize, float topSpace) {
    if (topSpace > 0) {
        auto spacer = new Widget{mContent};
        spacer->set_fixed_height((int)topSpace);
    }

    auto label = new Label{mContent, text, "sans-bold", fontSize};
    label->set_fixed_width(CONTENT_WIDTH);
    label->set_color(fontSize >= 16 ? HEADER_COLOR : SUBHEADER_COLOR);
}

void ImageInfoPanel::addRow(const string& key, const string& value, int indentation) {
    auto row = new Widget{mContent};
    row->set_layout(new BoxLayout{Orientation::Horizontal, Alignment::Minimum, 0, GAP});

    const int indent = std::min(indentation, MAX_INDENT_LEVELS) * INDENT;
    if (indent > 0) {
        auto spacer = new Widget{row};
        spacer->set_fixed_width(indent - GAP);
    }

    auto keyLabel = new Label{row, key, "sans", FONT_SIZE};
    keyLabel->set_fixed_width(KEY_WIDTH - indent);
    keyLabel->set_color(KEY_COLOR);

    // Some tags hold only spaces or padding: show them like an empty value instead of a zero-height label.
    const bool blank = value.find_first_not_of(" \t\r\n") == string::npos;
    auto valueLabel = new Label{row, blank ? string{" "} : value, "sans", FONT_SIZE};
    valueLabel->set_fixed_width(CONTENT_WIDTH - KEY_WIDTH - GAP);
    valueLabel->set_color(VALUE_COLOR);
}

void ImageInfoPanel::addRows(const AttributeNode& node, int indentation) {
    if (node.value.empty() && !node.children.empty()) {
        // A group without a value of its own: show its name as a small heading over its children.
        auto label = new Label{mContent, node.name, "sans-bold", FONT_SIZE - 1};
        label->set_fixed_width(CONTENT_WIDTH);
        label->set_color(SUBHEADER_COLOR);
    } else {
        addRow(node.name, node.value, indentation);
    }

    for (const auto& child : node.children) {
        addRows(child, indentation + 1);
    }
}

void ImageInfoPanel::setImage(const shared_ptr<Image>& image) {
    if (!image) {
        setContent("No image", {}, {});
        return;
    }

    vector<pair<string, string>> general;
    const auto size = image->displaySize();
    general.emplace_back("Dimensions", fmt::format("{} x {} px", size.x(), size.y()));
    if (image->size() != size) {
        general.emplace_back("Data window", fmt::format("{} x {} px", image->size().x(), image->size().y()));
    }

    const auto& path = image->path();
    error_code ec;
    if (const auto bytes = filesystem::file_size(path, ec); !ec) {
        general.emplace_back("File size", formatFileSize(bytes));
    }
    if (!path.empty()) {
        general.emplace_back("Folder", toString(path.parent_path()));
    }

    setContent(string{image->name()}, general, image->attributes());
}

void ImageInfoPanel::setContent(const string& title, span<const pair<string, string>> general, span<const AttributeNode> attributes) {
    const float scroll = mScroll->scroll();

    while (mContent->child_count() > 0) {
        mContent->remove_child_at(mContent->child_count() - 1);
    }

    addHeader(title, 17, 0);

    if (!general.empty()) {
        addHeader("General", 15, 10);
        for (const auto& [key, value] : general) {
            addRow(key, value, 0);
        }
    }

    // Each attribute tree (EXIF, XMP, ICC, ...) becomes a section; its top-level children are subsections.
    for (const auto& tab : attributes) {
        addHeader(tab.name, 15, 14);
        for (const auto& section : tab.children) {
            if (!section.name.empty()) {
                addHeader(section.name, FONT_SIZE, 4);
            }

            for (const auto& c : section.children) {
                addRows(c, 0);
            }
        }
    }

    mScroll->set_scroll(scroll);
}

} // namespace tev
