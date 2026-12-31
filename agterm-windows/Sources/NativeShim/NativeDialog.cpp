#include "NativeShim.h"
#include "NativeStrings.h"
#include "NativeChrome.h"

#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <commctrl.h>
#include <shobjidl.h>
#include <shlobj.h>

namespace {

constexpr char commonControls6[] =
    "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>"
    "<assembly xmlns=\"urn:schemas-microsoft-com:asm.v1\" manifestVersion=\"1.0\"><dependency><dependentAssembly>"
    "<assemblyIdentity type=\"win32\" name=\"Microsoft.Windows.Common-Controls\" version=\"6.0.0.0\" processorArchitecture=\"*\""
    " publicKeyToken=\"6595b64144ccf1df\" language=\"*\"/></dependentAssembly></dependency></assembly>";

// append copies `text` onto the end of `buffer`, of `capacity` units, cutting it short rather than overflowing; no STL,
// which windows-11-arm's Visual Studio refuses with this clang (windows.yml).
void append(wchar_t *buffer, size_t capacity, const wchar_t *text) {
    size_t length = lstrlenW(buffer);
    while (*text && length + 1 < capacity) buffer[length++] = *text++;
    buffer[length] = 0;
}

}  // namespace

// The themed controls are only in comctl32 6, which agterm-win's manifest-less executable never
// loads by default: an activation context from a manifest naming it loads that version beside the default one.
HANDLE nt_common_controls_context() {
    static HANDLE context = [] {
        static wchar_t path[MAX_PATH];
        DWORD length = GetTempPathW(MAX_PATH, path);
        if (length == 0 || length >= MAX_PATH - 32) return INVALID_HANDLE_VALUE;
        append(path, MAX_PATH, L"agterm-comctl6.manifest");
        HANDLE file = CreateFileW(path, GENERIC_WRITE, 0, nullptr, CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, nullptr);
        if (file == INVALID_HANDLE_VALUE) return INVALID_HANDLE_VALUE;
        DWORD written = 0;
        BOOL wrote = WriteFile(file, commonControls6, sizeof(commonControls6) - 1, &written, nullptr);
        CloseHandle(file);
        if (!wrote) return INVALID_HANDLE_VALUE;
        ACTCTXW request{};
        request.cbSize = sizeof(request);
        request.lpSource = path;
        return CreateActCtxW(&request);
    }();
    return context;
}

bool nt_common_controls_activate(uintptr_t *cookie) {
    HANDLE context = nt_common_controls_context();
    ULONG_PTR value = 0;
    if (context == INVALID_HANDLE_VALUE || !ActivateActCtx(context, &value)) return false;
    *cookie = value;
    return true;
}

void nt_common_controls_deactivate(uintptr_t cookie) { DeactivateActCtx(0, cookie); }

int32_t nt_pick_folder(void *owner, const uint16_t *title, const uint16_t *start, uint16_t *path, int32_t capacity) {
    if (!path || capacity < 1) return 0;
    path[0] = 0;
    HRESULT com = CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);
    int32_t picked = 0;
    IFileOpenDialog *dialog = nullptr;
    if (SUCCEEDED(CoCreateInstance(CLSID_FileOpenDialog, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&dialog)))) {
        DWORD options = 0;
        dialog->GetOptions(&options);
        dialog->SetOptions(options | FOS_PICKFOLDERS | FOS_FORCEFILESYSTEM | FOS_PATHMUSTEXIST);
        if (title && *title) dialog->SetTitle(reinterpret_cast<LPCWSTR>(title));
        IShellItem *folder = nullptr;
        if (start && *start && SUCCEEDED(SHCreateItemFromParsingName(reinterpret_cast<LPCWSTR>(start), nullptr, IID_PPV_ARGS(&folder)))) {
            dialog->SetFolder(folder);
            folder->Release();
        }
        IShellItem *item = nullptr;
        if (SUCCEEDED(dialog->Show(static_cast<HWND>(owner))) && SUCCEEDED(dialog->GetResult(&item))) {
            PWSTR chosen = nullptr;
            if (SUCCEEDED(item->GetDisplayName(SIGDN_FILESYSPATH, &chosen))) {
                if (lstrlenW(chosen) < capacity) {
                    lstrcpynW(reinterpret_cast<LPWSTR>(path), chosen, capacity);
                    picked = 1;
                }
                CoTaskMemFree(chosen);
            }
            item->Release();
        }
        dialog->Release();
    }
    if (SUCCEEDED(com)) CoUninitialize();
    return picked;
}

int32_t nt_pick_file(void *owner, const uint16_t *title, const uint16_t *start, const uint16_t *kind, const uint16_t *pattern,
                     uint16_t *path, int32_t capacity) {
    if (!path || capacity < 1) return 0;
    path[0] = 0;
    HRESULT com = CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);
    int32_t picked = 0;
    IFileOpenDialog *dialog = nullptr;
    if (SUCCEEDED(CoCreateInstance(CLSID_FileOpenDialog, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&dialog)))) {
        DWORD options = 0;
        dialog->GetOptions(&options);
        dialog->SetOptions(options | FOS_FORCEFILESYSTEM | FOS_FILEMUSTEXIST | FOS_PATHMUSTEXIST);
        if (title && *title) dialog->SetTitle(reinterpret_cast<LPCWSTR>(title));
        if (kind && *kind && pattern && *pattern) {
            COMDLG_FILTERSPEC types[] = {{reinterpret_cast<LPCWSTR>(kind), reinterpret_cast<LPCWSTR>(pattern)}, {nt::text("shim.allFiles", L"All files"), L"*.*"}};
            dialog->SetFileTypes(2, types);
        }
        IShellItem *folder = nullptr;
        if (start && *start && SUCCEEDED(SHCreateItemFromParsingName(reinterpret_cast<LPCWSTR>(start), nullptr, IID_PPV_ARGS(&folder)))) {
            dialog->SetFolder(folder);
            folder->Release();
        }
        IShellItem *item = nullptr;
        if (SUCCEEDED(dialog->Show(static_cast<HWND>(owner))) && SUCCEEDED(dialog->GetResult(&item))) {
            PWSTR chosen = nullptr;
            if (SUCCEEDED(item->GetDisplayName(SIGDN_FILESYSPATH, &chosen))) {
                if (lstrlenW(chosen) < capacity) {
                    lstrcpynW(reinterpret_cast<LPWSTR>(path), chosen, capacity);
                    picked = 1;
                }
                CoTaskMemFree(chosen);
            }
            item->Release();
        }
        dialog->Release();
    }
    if (SUCCEEDED(com)) CoUninitialize();
    return picked;
}

// showOpenWith owns `file`, a heap copy of the path, and frees it once the dialog is gone.
static DWORD WINAPI showOpenWith(void *file) {
    HRESULT com = CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);
    OPENASINFO info = {static_cast<LPCWSTR>(file), nullptr, static_cast<OPEN_AS_INFO_FLAGS>(OAIF_EXEC | OAIF_ALLOW_REGISTRATION)};
    SHOpenWithDialog(nullptr, &info);
    if (SUCCEEDED(com)) CoUninitialize();
    HeapFree(GetProcessHeap(), 0, file);
    return 0;
}

void nt_open_with(const uint16_t *path) {
    int length = lstrlenW(reinterpret_cast<LPCWSTR>(path));
    auto copy = static_cast<wchar_t *>(HeapAlloc(GetProcessHeap(), 0, (length + 1) * sizeof(wchar_t)));
    if (!copy) return;
    lstrcpynW(copy, reinterpret_cast<LPCWSTR>(path), length + 1);
    HANDLE thread = CreateThread(nullptr, 0, showOpenWith, copy, 0, nullptr);
    if (thread) CloseHandle(thread);
    else HeapFree(GetProcessHeap(), 0, copy);
}

int32_t nt_save_file(void *owner, const uint16_t *title, const uint16_t *start, const uint16_t *name, uint16_t *path,
                     int32_t capacity) {
    if (!path || capacity < 1) return 0;
    path[0] = 0;
    HRESULT com = CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);
    int32_t picked = 0;
    IFileSaveDialog *dialog = nullptr;
    if (SUCCEEDED(CoCreateInstance(CLSID_FileSaveDialog, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&dialog)))) {
        DWORD options = 0;
        dialog->GetOptions(&options);
        dialog->SetOptions(options | FOS_FORCEFILESYSTEM | FOS_PATHMUSTEXIST | FOS_OVERWRITEPROMPT);
        if (title && *title) dialog->SetTitle(reinterpret_cast<LPCWSTR>(title));
        if (name && *name) dialog->SetFileName(reinterpret_cast<LPCWSTR>(name));
        // without a type the dialog shows the name without its extension and an empty "Save as type"; the name's own
        // type comes first, so Save keeps the extension, and "All files" lets the user give another
        const wchar_t *dot = nullptr;
        for (const wchar_t *at = reinterpret_cast<LPCWSTR>(name); at && *at; ++at) {
            if (*at == L'.') dot = at;
            else if (*at == L'\\' || *at == L'/') dot = nullptr;
        }
        wchar_t pattern[64] = L"";
        if (dot && dot[1] && lstrlenW(dot) < 60) {
            lstrcpyW(pattern, L"*");
            lstrcatW(pattern, dot);
        }
        COMDLG_FILTERSPEC types[2] = {{pattern, pattern}, {nt::text("shim.allFiles", L"All files"), L"*.*"}};
        if (pattern[0]) {
            dialog->SetFileTypes(2, types);
            dialog->SetDefaultExtension(dot + 1);
        } else {
            dialog->SetFileTypes(1, types + 1);
        }
        IShellItem *folder = nullptr;
        if (start && *start && SUCCEEDED(SHCreateItemFromParsingName(reinterpret_cast<LPCWSTR>(start), nullptr, IID_PPV_ARGS(&folder)))) {
            dialog->SetFolder(folder);
            folder->Release();
        }
        IShellItem *item = nullptr;
        if (SUCCEEDED(dialog->Show(static_cast<HWND>(owner))) && SUCCEEDED(dialog->GetResult(&item))) {
            PWSTR chosen = nullptr;
            if (SUCCEEDED(item->GetDisplayName(SIGDN_FILESYSPATH, &chosen))) {
                if (lstrlenW(chosen) < capacity) {
                    lstrcpynW(reinterpret_cast<LPWSTR>(path), chosen, capacity);
                    picked = 1;
                }
                CoTaskMemFree(chosen);
            }
            item->Release();
        }
        dialog->Release();
    }
    if (SUCCEEDED(com)) CoUninitialize();
    return picked;
}
