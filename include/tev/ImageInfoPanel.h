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

#pragma once

#include <tev/Common.h>
#include <tev/Image.h>

#include <nanogui/vscrollpanel.h>
#include <nanogui/widget.h>

#include <memory>
#include <span>
#include <string>
#include <utility>
#include <vector>

namespace tev {

// Lucent: image info and metadata as a panel docked on the right of the image, like the inspector in Preview.
class ImageInfoPanel final : public nanogui::Widget {
public:
    static constexpr int WIDTH = 340;

    explicit ImageInfoPanel(nanogui::Widget* parent);

    // Rebuilds the rows for this image (or an empty state). Keeps the scroll position.
    void setImage(const std::shared_ptr<Image>& image);

    // Builds the rows from plain data. setImage() calls this; tests call it directly.
    void setContent(
        const std::string& title, std::span<const std::pair<std::string, std::string>> general, std::span<const AttributeNode> attributes
    );

    nanogui::Widget* content() const { return mContent; }
    nanogui::VScrollPanel* scrollPanel() const { return mScroll; }

    // Called from the viewer's layout pass.
    void setPanelHeight(int height);

private:
    void addHeader(const std::string& text, int fontSize, float topSpace);
    void addRow(const std::string& key, const std::string& value, int indentation);
    void addRows(const AttributeNode& node, int indentation);

    nanogui::VScrollPanel* mScroll = nullptr;
    nanogui::Widget* mContent = nullptr;
};

} // namespace tev
