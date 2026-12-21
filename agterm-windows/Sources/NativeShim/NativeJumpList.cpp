#include "NativeShim.h"

#include <windows.h>
#include <objbase.h>
#include <propidl.h>
#include <propsys.h>
#include <shobjidl.h>
#include <roapi.h>
#include <winstring.h>
#include <windows.foundation.h>
#include <windows.foundation.collections.h>
#include <windows.ui.startscreen.h>
#include <string.h>
#include <wchar.h>

// The taskbar Jump List (#833): static tasks, each a shell link to agterm.exe with its `--task` argument. An unpackaged
// agterm writes them with ICustomDestinationList under the AppUserModelID it took before its first window; a packaged
// one with WinRT's JumpList, whose items Windows starts inside the package, as the package's own path cannot be.

using namespace ABI::Windows::UI::StartScreen;
using ABI::Windows::Foundation::AsyncStatus;
using ABI::Windows::Foundation::IAsyncInfo;

namespace {

template <typename T> struct Ref {
    T *pointer = nullptr;
    Ref() = default;
    Ref(const Ref &) = delete;
    Ref &operator=(const Ref &) = delete;
    ~Ref() {
        if (pointer) pointer->Release();
    }
    T **put() { return &pointer; }
    void **raw() { return reinterpret_cast<void **>(&pointer); }
    T *operator->() const { return pointer; }
    T *get() const { return pointer; }
    explicit operator bool() const { return pointer != nullptr; }
};

struct HString {
    HSTRING value = nullptr;
    explicit HString(const wchar_t *text) { WindowsCreateString(text, static_cast<UINT32>(wcslen(text)), &value); }
    HString(const HString &) = delete;
    HString &operator=(const HString &) = delete;
    ~HString() { WindowsDeleteString(value); }
};

// fixed buffers, as in the rest of NativeShim: the C++ standard library's headers need a newer clang than Swift's on a
// runner with the latest MSVC STL
struct Task {
    wchar_t title[128];
    wchar_t arguments[128];
};

struct Request {
    wchar_t appID[256];
    wchar_t exe[MAX_PATH * 4];
    Task tasks[16];
    int count;
};

// copy copies `length` characters of `text` into `buffer`, cut to fit and terminated.
template <size_t N> void copy(wchar_t (&buffer)[N], const wchar_t *text, size_t length) {
    if (length >= N) length = N - 1;
    if (length) wmemcpy(buffer, text, length);
    buffer[length] = 0;
}

// parse reads `text`'s lines, each a title, a tab and the arguments, into `request`'s tasks.
void parse(const wchar_t *text, Request &request) {
    request.count = 0;
    for (const wchar_t *line = text; line && *line && request.count < 16;) {
        const wchar_t *end = wcschr(line, L'\n');
        if (!end) end = line + wcslen(line);
        const wchar_t *tab = static_cast<const wchar_t *>(wmemchr(line, L'\t', static_cast<size_t>(end - line)));
        if (tab) {
            Task &task = request.tasks[request.count++];
            copy(task.title, line, static_cast<size_t>(tab - line));
            copy(task.arguments, tab + 1, static_cast<size_t>(end - tab - 1));
        }
        line = *end ? end + 1 : end;
    }
}

// PKEY_Title, which a task link's label is read from
const PROPERTYKEY titleKey = {{0xF29F85E0, 0x4FF9, 0x1068, {0xAB, 0x91, 0x08, 0x00, 0x2B, 0x27, 0xB3, 0xD9}}, 2};

bool writeDestinationList(const Request &request) {
    Ref<ICustomDestinationList> list;
    if (FAILED(CoCreateInstance(CLSID_DestinationList, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(list.put())))) return false;
    list->SetAppID(request.appID);
    UINT slots = 0;
    Ref<IObjectArray> removed;
    if (FAILED(list->BeginList(&slots, IID_PPV_ARGS(removed.put())))) return false;
    Ref<IObjectCollection> collection;
    if (FAILED(CoCreateInstance(CLSID_EnumerableObjectCollection, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(collection.put())))) {
        list->AbortList();
        return false;
    }
    for (int index = 0; index < request.count; ++index) {
        const Task &task = request.tasks[index];
        Ref<IShellLinkW> link;
        if (FAILED(CoCreateInstance(CLSID_ShellLink, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(link.put())))) continue;
        link->SetPath(request.exe);
        link->SetArguments(task.arguments);
        link->SetIconLocation(request.exe, 0);
        link->SetDescription(task.title);
        Ref<IPropertyStore> properties;
        if (FAILED(link->QueryInterface(IID_PPV_ARGS(properties.put())))) continue;
        PROPVARIANT value;
        PropVariantInit(&value);
        size_t bytes = (wcslen(task.title) + 1) * sizeof(wchar_t);
        value.vt = VT_LPWSTR;
        value.pwszVal = static_cast<LPWSTR>(CoTaskMemAlloc(bytes));
        if (!value.pwszVal) continue;
        memcpy(value.pwszVal, task.title, bytes);
        bool titled = SUCCEEDED(properties->SetValue(titleKey, value)) && SUCCEEDED(properties->Commit());
        PropVariantClear(&value);
        if (titled) collection->AddObject(link.get());
    }
    Ref<IObjectArray> tasks;
    if (FAILED(collection->QueryInterface(IID_PPV_ARGS(tasks.put()))) || FAILED(list->AddUserTasks(tasks.get()))) {
        list->AbortList();
        return false;
    }
    return SUCCEEDED(list->CommitList());
}

// wait blocks this worker thread until an async operation or action ends; true when it completed.
template <typename T> bool wait(T *operation) {
    Ref<IAsyncInfo> info;
    if (FAILED(operation->QueryInterface(__uuidof(IAsyncInfo), info.raw()))) return false;
    for (int tries = 0; tries < 1000; ++tries) {
        AsyncStatus status;
        if (FAILED(info->get_Status(&status))) return false;
        if (status == AsyncStatus::Completed) return true;
        if (status != AsyncStatus::Started) return false;
        Sleep(10);
    }
    return false;
}

template <typename T> bool factory(const wchar_t *runtimeClass, Ref<T> &out) {
    HString name{runtimeClass};
    return SUCCEEDED(RoGetActivationFactory(name.value, __uuidof(T), out.raw()));
}

bool writePackagedList(const Request &request) {
    Ref<IJumpListStatics> statics;
    Ref<IJumpListItemStatics> items;
    if (!factory(RuntimeClass_Windows_UI_StartScreen_JumpList, statics) ||
        !factory(RuntimeClass_Windows_UI_StartScreen_JumpListItem, items)) return false;
    boolean supported = false;
    if (FAILED(statics->IsSupported(&supported)) || !supported) return false;
    Ref<ABI::Windows::Foundation::IAsyncOperation<JumpList *>> loading;
    if (FAILED(statics->LoadCurrentAsync(loading.put())) || !wait(loading.get())) return false;
    Ref<IJumpList> list;
    if (FAILED(loading->GetResults(list.put()))) return false;
    Ref<ABI::Windows::Foundation::Collections::IVector<JumpListItem *>> entries;
    if (FAILED(list->get_Items(entries.put()))) return false;
    entries->Clear();
    for (int index = 0; index < request.count; ++index) {
        const Task &task = request.tasks[index];
        HString arguments(task.arguments), title(task.title);
        Ref<IJumpListItem> item;
        if (SUCCEEDED(items->CreateWithArguments(arguments.value, title.value, item.put()))) entries->Append(item.get());
    }
    list->put_SystemGroupKind(JumpListSystemGroupKind_None);
    Ref<ABI::Windows::Foundation::IAsyncAction> saving;
    return SUCCEEDED(list->SaveAsync(saving.put())) && wait(saving.get());
}

DWORD WINAPI writeList(void *parameter) {
    Request *request = static_cast<Request *>(parameter);
    bool packaged = nt_is_packaged() != 0;
    if (packaged) {
        RoInitialize(RO_INIT_MULTITHREADED);
        if (!writePackagedList(*request)) OutputDebugStringW(L"agterm: the packaged Jump List was not written\n");
        RoUninitialize();
    } else {
        CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);
        if (!writeDestinationList(*request)) OutputDebugStringW(L"agterm: the Jump List was not written\n");
        CoUninitialize();
    }
    delete request;
    return 0;
}

}  // namespace

extern "C" void nt_set_app_id(const uint16_t *app_id) {
    if (nt_is_packaged() || !app_id) return;
    SetCurrentProcessExplicitAppUserModelID(reinterpret_cast<const wchar_t *>(app_id));
}

extern "C" void nt_set_jump_list(const uint16_t *app_id, const uint16_t *exe, const uint16_t *tasks) {
    if (!app_id || !exe) return;
    auto request = new Request{};
    const wchar_t *appID = reinterpret_cast<const wchar_t *>(app_id), *path = reinterpret_cast<const wchar_t *>(exe);
    copy(request->appID, appID, wcslen(appID));
    copy(request->exe, path, wcslen(path));
    parse(reinterpret_cast<const wchar_t *>(tasks), *request);
    HANDLE thread = CreateThread(nullptr, 0, writeList, request, 0, nullptr);
    if (thread) CloseHandle(thread); else delete request;
}
