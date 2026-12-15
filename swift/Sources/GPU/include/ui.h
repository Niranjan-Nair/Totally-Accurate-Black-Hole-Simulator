// The panel's and the readout's widgets, over Dear ImGui. Called between window_begin and window_draw_ui.
#ifndef UI_H
#define UI_H
#include <stdbool.h>
#ifdef __cplusplus
extern "C" {
#endif

typedef enum { UI_NOTHING, UI_MOVED, UI_TYPED, UI_RESET } UiChange;

void ui_panel_width(double points);   // of the strip on the window's right, 0 when it is hidden: first, each frame
void ui_panel_begin(void);
void ui_panel_end(void);
void ui_scroll_begin(int tab);        // the part under the tabs: each tab keeps its own place
void ui_scroll_end(void);
bool ui_tab(const char *name, bool on, int at, int of);

/// A titled group. True when its Reset is pressed (shown only if changed)
bool ui_group(const char *title, bool changed);
void ui_group_end(void);
/// A name, a slider and the value, which can be typed over. shown: the value as it reads; typing: as it starts when typed
UiChange ui_slider(const char *name, const char *help, double *value, double least, double most, bool log, const char *shown, const char *typing, double *typed);
bool ui_toggle(const char *name, const char *help, bool *on);
/// names: separated by \n. True when another is chosen
bool ui_choice(const char *name, const char *help, const char *names, int *chosen);
void ui_fact(const char *name, const char *value);
void ui_note(const char *text);
bool ui_button(const char *name, const char *help, int at, int of);
bool ui_menu_begin(const char *name, const char *help);
void ui_menu_title(const char *title);
bool ui_menu_item(const char *name, const char *help);
void ui_menu_end(void);

/// The table over the picture, bottom left
void ui_readout_begin(void);
void ui_readout_row(const char *name, const char *value);
void ui_readout_end(const char *hint);
/// The buttons over the picture, at its top
void ui_bar_begin(void);
bool ui_bar_button(const char *name, const char *help, bool enabled);
void ui_bar_end(void);
/// The list of keys, in the middle of the picture. False once it is closed
bool ui_list_begin(const char *title);
void ui_list_title(const char *title);
void ui_list_row(const char *key, const char *what);
bool ui_list_end(void);

#ifdef __cplusplus
}
#endif
#endif
