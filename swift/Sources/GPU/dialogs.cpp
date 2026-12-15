// The system's dialogs: to open a file, to save one, and to say that something failed.
#include "gpu.h"
#include <cstdio>
#include <cstring>
#include <string>
#ifdef _WIN32
#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#include <windows.h>
#include <commdlg.h>

static std::wstring wide(const char *s) {
    int n = MultiByteToWideChar(CP_UTF8, 0, s, -1, nullptr, 0);
    std::wstring w(size_t(n > 0 ? n : 1), L'\0');
    if (n > 0) MultiByteToWideChar(CP_UTF8, 0, s, -1, &w[0], n);
    w.resize(wcslen(w.c_str()));
    return w;
}

static bool ask(bool save, const char *title, const char *kind, const char *extension, const char *name, char *path, size_t room) {
    std::wstring ext = wide(extension), filter = wide(kind) + L" (*." + ext + L")";
    filter += L'\0';
    filter += L"*." + ext;
    filter += L'\0';
    filter += L'\0';
    std::wstring t = wide(title);
    wchar_t file[4096] = L"";
    if (name) wcsncpy_s(file, wide(name).c_str(), _TRUNCATE);

    OPENFILENAMEW o = {};
    o.lStructSize = sizeof o;
    o.hwndOwner = GetActiveWindow();
    o.lpstrFilter = filter.c_str();
    o.lpstrFile = file;
    o.nMaxFile = 4096;
    o.lpstrTitle = t.c_str();
    o.lpstrDefExt = ext.c_str();
    o.Flags = OFN_NOCHANGEDIR | OFN_HIDEREADONLY | (save ? OFN_OVERWRITEPROMPT | OFN_PATHMUSTEXIST : OFN_FILEMUSTEXIST);
    if (!(save ? GetSaveFileNameW(&o) : GetOpenFileNameW(&o))) return false;
    return WideCharToMultiByte(CP_UTF8, 0, file, -1, path, int(room), nullptr, nullptr) > 0;
}
bool dialog_open(const char *title, const char *kind, const char *extension, char *path, size_t room) { return ask(false, title, kind, extension, nullptr, path, room); }
bool dialog_save(const char *title, const char *kind, const char *extension, const char *name, char *path, size_t room) { return ask(true, title, kind, extension, name, path, room); }
void dialog_message(const char *title, const char *text) {
    fprintf(stderr, "%s\n%s\n", title, text);
    if (GetConsoleWindow()) return;   // (a still, or a report: it has been said)
    MessageBoxW(GetActiveWindow(), wide(text).c_str(), wide(title).c_str(), MB_OK | MB_ICONERROR);
}
void console_attach(void) {
    HANDLE out = GetStdHandle(STD_OUTPUT_HANDLE);
    if ((!out || out == INVALID_HANDLE_VALUE) && AttachConsole(ATTACH_PARENT_PROCESS)) {   // (else: a terminal's own, or sent to a file)
        freopen("CONOUT$", "w", stdout);
        freopen("CONOUT$", "w", stderr);
    }
    SetConsoleOutputCP(CP_UTF8);
}
#else   // (only Windows has the app; elsewhere this is built to check it)
bool dialog_open(const char *, const char *, const char *, char *, size_t) { return false; }
bool dialog_save(const char *, const char *, const char *, const char *, char *, size_t) { return false; }
void dialog_message(const char *title, const char *text) { fprintf(stderr, "%s\n%s\n", title, text); }
void console_attach(void) {}
#endif
