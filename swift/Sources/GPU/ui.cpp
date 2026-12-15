// The widgets of the panel beside the picture and of what lies over it (see ui.h).
#include "ui.h"
#include "imgui.h"
#include "imgui_internal.h"
#include <algorithm>
#include <cmath>
#include <cstdlib>
#include <string>

static float scale() { return ImGui::GetStyle().FontScaleDpi; }
static float panelWidth = 0;
static const ImVec4 ACCENT(0.04f, 0.52f, 1.0f, 1.0f);

static void hint(const char *help) {
    if (help && *help && ImGui::IsItemHovered(ImGuiHoveredFlags_DelayNormal | ImGuiHoveredFlags_NoSharedDelay)) {
        ImGui::BeginTooltip();
        ImGui::PushTextWrapPos(300 * scale());
        ImGui::TextUnformatted(help);
        ImGui::PopTextWrapPos();
        ImGui::EndTooltip();
    }
}

void ui_panel_width(double points) { panelWidth = float(points) * scale(); }
void ui_panel_begin(void) {
    ImVec2 all = ImGui::GetIO().DisplaySize;
    ImGui::SetNextWindowPos(ImVec2(all.x - panelWidth, 0));
    ImGui::SetNextWindowSize(ImVec2(panelWidth, all.y));
    ImGui::PushStyleVar(ImGuiStyleVar_WindowRounding, 0.0f);
    ImGui::Begin("##panel", nullptr, ImGuiWindowFlags_NoDecoration | ImGuiWindowFlags_NoMove | ImGuiWindowFlags_NoSavedSettings | ImGuiWindowFlags_NoBringToFrontOnFocus | ImGuiWindowFlags_NoScrollWithMouse);
    ImGui::PopStyleVar();
}
void ui_panel_end(void) { ImGui::End(); }
void ui_scroll_begin(int tab) {
    ImGui::Separator();
    ImGui::PushID(tab);
    ImGui::BeginChild("##rows", ImVec2(0, 0), ImGuiChildFlags_None);
}
void ui_scroll_end(void) { ImGui::EndChild(); ImGui::PopID(); }

static float share(int at, int of) {   // a row's width, shared out
    float gap = ImGui::GetStyle().ItemSpacing.x / 2;
    if (at > 0) ImGui::SameLine(0, gap);
    return (ImGui::GetContentRegionAvail().x - gap * float(of - at - 1)) / float(of - at);
}

bool ui_tab(const char *name, bool on, int at, int of) {
    float w = share(at, of);
    ImGui::PushStyleColor(ImGuiCol_Button, on ? ImVec4(1, 1, 1, 0.14f) : ImVec4(0, 0, 0, 0));
    ImGui::PushStyleColor(ImGuiCol_Text, on ? ImVec4(0.35f, 0.68f, 1, 1) : ImGui::GetStyleColorVec4(ImGuiCol_TextDisabled));
    bool hit = ImGui::Button(name, ImVec2(w, 28 * scale()));
    ImGui::PopStyleColor(2);
    return hit;
}

bool ui_group(const char *title, bool changed) {
    ImGui::PushID(title);
    ImGui::Dummy(ImVec2(0, 4 * scale()));
    ImGui::AlignTextToFramePadding();
    ImGui::TextColored(ImVec4(1, 1, 1, 1), "%s", title);
    bool hit = false;
    if (changed) {
        ImGui::SameLine();
        float w = ImGui::CalcTextSize("Reset").x + ImGui::GetStyle().FramePadding.x * 2;
        ImGui::SetCursorPosX(ImGui::GetCursorPosX() + std::max(0.0f, ImGui::GetContentRegionAvail().x - w));
        ImGui::PushStyleColor(ImGuiCol_Button, ImVec4(0, 0, 0, 0));
        ImGui::PushStyleColor(ImGuiCol_Text, ImVec4(0.35f, 0.68f, 1, 1));
        hit = ImGui::Button("Reset");
        ImGui::PopStyleColor(2);
    }
    return hit;
}
void ui_group_end(void) { ImGui::Dummy(ImVec2(0, 6 * scale())); ImGui::PopID(); }

static void name_column(const char *name, const char *help, float width) {
    ImGui::AlignTextToFramePadding();
    ImVec2 at = ImGui::GetCursorScreenPos();
    ImGui::PushClipRect(at, ImVec2(at.x + width, at.y + ImGui::GetFrameHeight()), true);
    ImGui::TextUnformatted(name);
    ImGui::PopClipRect();
    hint(help);
}

UiChange ui_slider(const char *name, const char *help, double *value, double least, double most, bool log, const char *shown, const char *typing, double *typed) {
    static ImGuiID editing = 0;   // (one value is typed at a time)
    static char text[64];
    static bool focus = false;
    UiChange change = UI_NOTHING;
    const float names = 122 * scale(), values = 84 * scale(), gap = ImGui::GetStyle().ItemSpacing.x;

    ImGui::PushID(name);
    ImGuiID me = ImGui::GetID("value");
    std::string tip = std::string(help && *help ? help : "") + (help && *help ? "\n\n" : "") + "Click the value to type one. Double-click the name for the default.";
    float left = ImGui::GetCursorPosX();
    name_column(name, tip.c_str(), names - 4);
    if (ImGui::IsItemHovered() && ImGui::IsMouseDoubleClicked(0)) change = UI_RESET;

    ImGui::SameLine();
    ImGui::SetCursorPosX(left + names);
    ImGui::SetNextItemWidth(std::max(20.0f, ImGui::GetContentRegionAvail().x - values - gap));
    double v = std::min(std::max(*value, least), most);
    if (ImGui::SliderScalar("##slider", ImGuiDataType_Double, &v, &least, &most, "", ImGuiSliderFlags_NoInput | ImGuiSliderFlags_NoRoundToFormat | (log ? ImGuiSliderFlags_Logarithmic : 0))) {
        *value = v;
        change = UI_MOVED;
    }

    ImGui::SameLine();
    if (editing == me) {
        ImGui::SetNextItemWidth(-1);
        if (focus) ImGui::SetKeyboardFocusHere();
        bool done = ImGui::InputText("##typed", text, sizeof text, ImGuiInputTextFlags_EnterReturnsTrue | ImGuiInputTextFlags_AutoSelectAll);
        bool left_ = !focus && ImGui::IsItemDeactivated();
        focus = false;
        if (done || left_) {
            editing = 0;
            std::string digits;
            for (char c : std::string(text)) if (c != ',' && c != ' ') digits += c;
            char *end = nullptr;
            double x = strtod(digits.c_str(), &end);
            if (!ImGui::IsKeyPressed(ImGuiKey_Escape) && end != digits.c_str() && std::isfinite(x)) { *typed = x; change = UI_TYPED; }
        }
    } else {
        ImGui::PushStyleVar(ImGuiStyleVar_ButtonTextAlign, ImVec2(1, 0.5f));
        ImGui::PushID("value");
        if (ImGui::Button((std::string(shown) + "###v").c_str(), ImVec2(-1, 0))) { editing = me; focus = true; snprintf(text, sizeof text, "%s", typing); }
        ImGui::PopID();
        ImGui::PopStyleVar();
        hint(tip.c_str());
    }
    ImGui::PopID();
    return change;
}

bool ui_toggle(const char *name, const char *help, bool *on) {
    ImGui::PushID(name);
    name_column(name, help, ImGui::GetContentRegionAvail().x - 44 * scale());
    ImGui::SameLine();
    float h = ImGui::GetFrameHeight() * 0.8f, w = h * 1.75f;
    ImGui::SetCursorPosX(ImGui::GetCursorPosX() + std::max(0.0f, ImGui::GetContentRegionAvail().x - w));
    ImVec2 p = ImGui::GetCursorScreenPos();
    p.y += (ImGui::GetFrameHeight() - h) / 2;
    bool hit = ImGui::InvisibleButton("##switch", ImVec2(w, ImGui::GetFrameHeight()), ImGuiButtonFlags_EnableNav);
    if (hit) *on = !*on;
    hint(help);
    auto d = ImGui::GetWindowDrawList();
    d->AddRectFilled(p, ImVec2(p.x + w, p.y + h), ImGui::GetColorU32(*on ? ACCENT : ImVec4(1, 1, 1, 0.2f)), h / 2);
    d->AddCircleFilled(ImVec2(*on ? p.x + w - h / 2 : p.x + h / 2, p.y + h / 2), h / 2 - 2 * scale(), IM_COL32_WHITE);
    ImGui::PopID();
    return hit;
}

bool ui_choice(const char *name, const char *help, const char *names, int *chosen) {
    ImGui::PushID(*name ? name : names);
    if (*name) {
        float left = ImGui::GetCursorPosX();
        name_column(name, help, 118 * scale());
        ImGui::SameLine();
        ImGui::SetCursorPosX(left + 122 * scale());
    }
    std::string all = names;
    int of = 1 + int(std::count(all.begin(), all.end(), '\n'));
    bool hit = false;
    for (int i = 0, from = 0; i < of; i++) {
        size_t to = all.find('\n', size_t(from));
        std::string one = all.substr(size_t(from), to == std::string::npos ? to : to - size_t(from));
        from = int(to) + 1;
        float w = share(i, of);
        bool on = *chosen == i;
        if (on) { ImGui::PushStyleColor(ImGuiCol_Button, ImVec4(0.04f, 0.42f, 0.86f, 1)); ImGui::PushStyleColor(ImGuiCol_ButtonHovered, ImVec4(0.04f, 0.42f, 0.86f, 1)); }
        if (ImGui::Button(one.c_str(), ImVec2(w, 0)) && !on) { *chosen = i; hit = true; }
        if (on) ImGui::PopStyleColor(2);
        hint(help);
    }
    ImGui::PopID();
    return hit;
}

void ui_fact(const char *name, const char *value) {
    ImGui::TextDisabled("%s", name);
    float w = ImGui::CalcTextSize(value).x, room = ImGui::GetContentRegionAvail().x;
    float nameWidth = *name ? ImGui::CalcTextSize(name).x + 8 * scale() : 0;
    if (w + nameWidth <= room) {
        ImGui::SameLine(0, 0);
        ImGui::SetCursorPosX(ImGui::GetCursorPosX() + ImGui::GetContentRegionAvail().x - w);
        ImGui::TextUnformatted(value);
    } else {   // (too long for one line)
        ImGui::Indent(12 * scale());
        ImGui::TextWrapped("%s", value);
        ImGui::Unindent(12 * scale());
    }
}
void ui_note(const char *text) { ImGui::PushStyleColor(ImGuiCol_Text, ImGui::GetStyleColorVec4(ImGuiCol_TextDisabled)); ImGui::TextWrapped("%s", text); ImGui::PopStyleColor(); }
bool ui_button(const char *name, const char *help, int at, int of) { bool hit = ImGui::Button(name, ImVec2(share(at, of), 26 * scale())); hint(help); return hit; }

bool ui_menu_begin(const char *name, const char *help) {
    if (ImGui::Button((std::string(name) + "##menu").c_str(), ImVec2(-1, 26 * scale()))) ImGui::OpenPopup(name);
    hint(help);
    return ImGui::BeginPopup(name);
}
void ui_menu_title(const char *title) { ImGui::SeparatorText(title); }
bool ui_menu_item(const char *name, const char *help) { bool hit = ImGui::MenuItem(name); hint(help); return hit; }
void ui_menu_end(void) { ImGui::EndPopup(); }

static const ImGuiWindowFlags OVER = ImGuiWindowFlags_NoDecoration | ImGuiWindowFlags_NoMove | ImGuiWindowFlags_NoSavedSettings | ImGuiWindowFlags_AlwaysAutoResize | ImGuiWindowFlags_NoFocusOnAppearing | ImGuiWindowFlags_NoNav;

void ui_readout_begin(void) {
    ImVec2 all = ImGui::GetIO().DisplaySize;
    ImGui::SetNextWindowPos(ImVec2(14 * scale(), all.y - 14 * scale()), ImGuiCond_Always, ImVec2(0, 1));
    ImGui::SetNextWindowBgAlpha(0.6f);
    ImGui::SetNextWindowSizeConstraints(ImVec2(280 * scale(), 0), ImVec2(FLT_MAX, FLT_MAX));
    ImGui::PushStyleColor(ImGuiCol_WindowBg, ImVec4(0, 0, 0, 1));
    ImGui::Begin("##readout", nullptr, OVER | ImGuiWindowFlags_NoInputs);   // (dragging over it still turns the camera)
}
void ui_readout_row(const char *name, const char *value) {
    ImGui::TextColored(ImVec4(1, 1, 1, 0.6f), "%s", name);
    ImGui::SameLine(110 * scale());
    ImGui::TextUnformatted(value);
}
void ui_readout_end(const char *what) {
    if (what && *what) { ImGui::Dummy(ImVec2(0, 2)); ImGui::TextColored(ImVec4(1, 1, 1, 0.45f), "%s", what); }
    ImGui::End();
    ImGui::PopStyleColor();
}

static bool first = true;   // (of the bar's buttons)
void ui_bar_begin(void) {
    first = true;
    float picture = ImGui::GetIO().DisplaySize.x - panelWidth;
    ImGui::SetNextWindowPos(ImVec2(picture / 2, 12 * scale()), ImGuiCond_Always, ImVec2(0.5f, 0));
    ImGui::SetNextWindowBgAlpha(0.6f);
    ImGui::PushStyleVar(ImGuiStyleVar_WindowPadding, ImVec2(6 * scale(), 6 * scale()));
    ImGui::Begin("##bar", nullptr, OVER);
    ImGui::PopStyleVar();
}
bool ui_bar_button(const char *name, const char *help, bool enabled) {
    if (!first) ImGui::SameLine();
    first = false;
    ImGui::BeginDisabled(!enabled);
    bool hit = ImGui::Button(name);
    ImGui::EndDisabled();
    hint(help);
    return hit;
}
void ui_bar_end(void) { ImGui::End(); }

static bool listOpen = true;
bool ui_list_begin(const char *title) {
    float picture = ImGui::GetIO().DisplaySize.x - panelWidth;
    ImGui::SetNextWindowPos(ImVec2(picture / 2, ImGui::GetIO().DisplaySize.y / 2), ImGuiCond_Always, ImVec2(0.5f, 0.5f));
    ImGui::SetNextWindowBgAlpha(0.96f);
    ImGui::SetNextWindowSizeConstraints(ImVec2(320 * scale(), 0), ImVec2(FLT_MAX, FLT_MAX));
    listOpen = true;
    ImGui::Begin("##list", nullptr, OVER);
    ImGui::TextUnformatted(title);
    ImGui::SameLine();
    float w = ImGui::CalcTextSize("Close").x + ImGui::GetStyle().FramePadding.x * 2;
    ImGui::SetCursorPosX(ImGui::GetCursorPosX() + std::max(0.0f, ImGui::GetContentRegionAvail().x - w));
    if (ImGui::Button("Close")) listOpen = false;
    return true;
}
void ui_list_title(const char *title) { ImGui::Dummy(ImVec2(0, 2 * scale())); ImGui::TextDisabled("%s", title); }
void ui_list_row(const char *key, const char *what) {
    ImGui::TextColored(ImVec4(0.6f, 0.8f, 1, 1), "%s", key);
    ImGui::SameLine(96 * scale());
    ImGui::TextUnformatted(what);
}
bool ui_list_end(void) { ImGui::End(); return listOpen; }
