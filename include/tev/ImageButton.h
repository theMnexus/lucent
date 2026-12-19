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

#include <nanogui/textbox.h>
#include <nanogui/widget.h>

#include <array>
#include <string>

namespace tev {

class ImageButton final : public nanogui::Widget {
public:
    ImageButton(nanogui::Widget* parent, std::string_view caption, bool canBeReference);

    nanogui::Vector2i preferred_size_impl(NVGcontext* ctx) const override;

    bool mouse_button_event(const nanogui::Vector2i& p, int button, bool down, int modifiers) override;

    std::array<std::string_view, 4> getCaptionPieces(size_t cutoff) const;

    float getCaptionWidth(NVGcontext* ctx, size_t cutoff) const;

    void draw(NVGcontext* ctx) override;

    void set_theme(nanogui::Theme* theme) override {
        if (theme != m_theme.get()) {
            preferred_size_changed();
            nanogui::Widget::set_theme(theme);
            nanogui::Theme* captionTextBoxTheme = new nanogui::Theme(*theme);
            captionTextBoxTheme->m_text_box_font_size = m_font_size;
            captionTextBoxTheme->m_text_color = nanogui::Color(255, 255);
            mCaptionTextBox->set_theme(captionTextBoxTheme);
        }
    }

    std::string_view caption() const { return mCaption; }

    void setCaption(std::string_view caption) {
        if (caption != mCaption) {
            preferred_size_changed();
            mCaption = caption;

            // Reset drawing state
            mSizeForWhichCutoffWasComputed = {0};
            mHighlightBegin = 0;
            mHighlightEnd = 0;

            if (mCaptionChangeCallback) {
                mCaptionChangeCallback();
            }
        }
    }

    void setReferenceCallback(const std::function<void(bool)>& callback) { mReferenceCallback = callback; }

    void setIsReference(bool isReference) { mIsReference = isReference; }

    bool isReference() const { return mIsReference; }

    void setSelectedCallback(const std::function<void()>& callback) { mSelectedCallback = callback; }

    void setCaptionChangeCallback(const std::function<void()>& callback) { mCaptionChangeCallback = callback; }

    void setIsSelected(bool isSelected) { mIsSelected = isSelected; }

    bool isSelected() const { return mIsSelected; }

    void setId(size_t id) {
        if (id != mId) {
            preferred_size_changed();
            mId = id;
        }
    }

    size_t id() const { return mId; }

    // Lucent: similar-images group, drawn as a colored bar on the left edge. 0 = none.
    void setGroup(size_t group) {
        if (group != mGroup) {
            preferred_size_changed();
            mGroup = group;
            mSizeForWhichCutoffWasComputed = {0};
        }
    }
    size_t group() const { return mGroup; }

    // Lucent: number of group members hidden behind this button while groups are collapsed.
    void setHiddenCount(size_t count) {
        if (count != mHiddenCount) {
            preferred_size_changed();
            mHiddenCount = count;
            mSizeForWhichCutoffWasComputed = {0};
        }
    }
    std::string idText() const { return mHiddenCount > 0 ? std::to_string(mId) + " +" + std::to_string(mHiddenCount) : std::to_string(mId); }

    // Lucent: the first visible row of a group shows a disclosure triangle; a click on the left strip toggles that group.
    void setGroupHead(bool isHead, bool collapsed) {
        mIsGroupHead = isHead;
        mGroupCollapsed = collapsed;
    }
    void setGroupToggleCallback(const std::function<void(size_t)>& callback) { mGroupToggleCallback = callback; }
    // `p` in the parent's coordinates, like mouse_button_event.
    bool hitsGroupToggle(const nanogui::Vector2i& p) const { return mGroup != 0 && contains(p) && p.x() - m_pos.x() < GROUP_TOGGLE_WIDTH; }
    static constexpr int GROUP_TOGGLE_WIDTH = 18;
    int groupIndent() const { return mGroup != 0 ? 12 : 0; }

    void setHighlightRange(size_t begin, size_t end);

    void showTextBox();
    void hideTextBox();

    bool textBoxVisible() const { return mCaptionTextBox->visible(); }

private:
    std::string mCaption;
    nanogui::TextBox* mCaptionTextBox;

    bool mCanBeReference;

    bool mIsReference = false;
    std::function<void(bool)> mReferenceCallback;

    bool mIsSelected = false;
    std::function<void()> mSelectedCallback;

    std::function<void()> mCaptionChangeCallback;

    size_t mId = 0;
    size_t mGroup = 0;
    size_t mHiddenCount = 0;
    bool mIsGroupHead = false;
    bool mGroupCollapsed = false;
    std::function<void(size_t)> mGroupToggleCallback;
    size_t mCutoff = 0;
    mutable nanogui::Vector2i mSizeForWhichCutoffWasComputed = {0};

    size_t mHighlightBegin = 0;
    size_t mHighlightEnd = 0;
};

} // namespace tev
