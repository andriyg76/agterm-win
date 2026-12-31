#include "NativeShim.h"
#include "NativeStrings.h"

#include <windows.h>
#include <ole2.h>
#include <uiautomation.h>

#include <stdlib.h>
#include <string.h>

// A HUD panel in UI Automation: a group named by the text it shows, holding its links as hyperlinks whose Invoke posts
// NT_HUD_INVOKE to the panel, so a screen reader reaches what Ctrl+click reaches. The panel never takes the keyboard.
// No C++ standard library here: the hosted MSVC STL refuses Swift's Clang (STL1000).

namespace {

wchar_t *wide(const uint16_t *value) {
    const wchar_t *from = value ? reinterpret_cast<const wchar_t *>(value) : L"";
    const size_t size = (wcslen(from) + 1) * sizeof(wchar_t);
    wchar_t *copy = static_cast<wchar_t *>(malloc(size));
    if (copy) memcpy(copy, from, size);
    return copy;
}

struct Link {
    wchar_t *text, *target;
    RECT rect;
};

// Content is one published state, immutable and shared by reference: UI Automation may call a provider off the UI
// thread, which sets and drops the content, so every read holds its own reference.
struct Content {
    LONG references;
    wchar_t *name;
    Link *links;
    int count;
    int64_t generation;
};

void release(Content *content) {
    if (!content || InterlockedDecrement(&content->references)) return;
    for (int index = 0; index < content->count; ++index) {
        free(content->links[index].text);
        free(content->links[index].target);
    }
    free(content->links);
    free(content->name);
    free(content);
}

// Held is a reference to a window's content for one call, none when the window has none.
class Held {
public:
    explicit Held(Content *content = nullptr) : content(content) {}
    ~Held() { release(content); }
    Held(const Held &) = delete;
    Held &operator=(const Held &) = delete;
    Content *operator->() const { return content; }
    explicit operator bool() const { return content != nullptr; }
    bool has(int64_t generation, int index) const {
        return content && content->generation == generation && index >= 0 && index < content->count;
    }

private:
    Content *content;
};

struct Entry {
    HWND window;
    Content *content;
    Entry *next;
};

Entry *entries = nullptr;
SRWLOCK lock = SRWLOCK_INIT;

VARIANT text(const wchar_t *value) {
    VARIANT result;
    VariantInit(&result);
    result.vt = VT_BSTR;
    result.bstrVal = SysAllocString(value);
    return result;
}

VARIANT integer(int value) {
    VARIANT result;
    VariantInit(&result);
    result.vt = VT_I4;
    result.lVal = value;
    return result;
}

VARIANT flag(bool value) {
    VARIANT result;
    VariantInit(&result);
    result.vt = VT_BOOL;
    result.boolVal = value ? VARIANT_TRUE : VARIANT_FALSE;
    return result;
}

UiaRect screenRect(HWND window, RECT rect) {
    POINT origin{rect.left, rect.top};
    ClientToScreen(window, &origin);
    return UiaRect{static_cast<double>(origin.x), static_cast<double>(origin.y), static_cast<double>(rect.right - rect.left),
                   static_cast<double>(rect.bottom - rect.top)};
}

Content *contentOf(HWND window) {
    if (!IsWindow(window)) return nullptr;
    Content *found = nullptr;
    AcquireSRWLockShared(&lock);
    for (Entry *entry = entries; entry; entry = entry->next) {
        if (entry->window != window) continue;
        found = entry->content;
        InterlockedIncrement(&found->references);
        break;
    }
    ReleaseSRWLockShared(&lock);
    return found;
}

// swap puts `content` in as `window`'s, nullptr dropping it, and gives back the reference the window held.
Content *swap(HWND window, Content *content) {
    Content *previous = nullptr;
    AcquireSRWLockExclusive(&lock);
    Entry **link = &entries;
    while (*link && (*link)->window != window) link = &(*link)->next;
    if (*link) {
        previous = (*link)->content;
        if (content) (*link)->content = content;
        else {
            Entry *gone = *link;
            *link = gone->next;
            free(gone);
        }
    } else if (content) {
        Entry *entry = static_cast<Entry *>(malloc(sizeof(Entry)));
        if (entry) {
            *entry = Entry{window, content, entries};
            entries = entry;
        } else {
            previous = content;
        }
    }
    ReleaseSRWLockExclusive(&lock);
    return previous;
}

IRawElementProviderFragment *rootOf(HWND window);
IRawElementProviderFragment *linkOf(HWND window, int64_t generation, int index);

// Base answers the parts both elements share; a link outlives the content it was made from only as an element that is
// no longer available.
class Base : public IRawElementProviderSimple, public IRawElementProviderFragment {
public:
    explicit Base(HWND window) : window(window) {}
    virtual ~Base() = default;

    ULONG STDMETHODCALLTYPE AddRef() override { return InterlockedIncrement(&references); }
    ULONG STDMETHODCALLTYPE Release() override {
        const LONG left = InterlockedDecrement(&references);
        if (!left) delete this;
        return left;
    }
    HRESULT STDMETHODCALLTYPE get_ProviderOptions(ProviderOptions *options) override {
        *options = static_cast<ProviderOptions>(ProviderOptions_ServerSideProvider | ProviderOptions_UseComThreading);
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE GetEmbeddedFragmentRoots(SAFEARRAY **out) override {
        *out = nullptr;
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE SetFocus() override { return UIA_E_INVALIDOPERATION; }

protected:
    LONG references = 1;
    HWND window;
};

class Root final : public Base, public IRawElementProviderFragmentRoot {
public:
    using Base::Base;

    HRESULT STDMETHODCALLTYPE QueryInterface(REFIID id, void **out) override {
        if (id == __uuidof(IUnknown) || id == __uuidof(IRawElementProviderSimple)) *out = static_cast<IRawElementProviderSimple *>(this);
        else if (id == __uuidof(IRawElementProviderFragment)) *out = static_cast<IRawElementProviderFragment *>(this);
        else if (id == __uuidof(IRawElementProviderFragmentRoot)) *out = static_cast<IRawElementProviderFragmentRoot *>(this);
        else { *out = nullptr; return E_NOINTERFACE; }
        AddRef();
        return S_OK;
    }
    ULONG STDMETHODCALLTYPE AddRef() override { return Base::AddRef(); }
    ULONG STDMETHODCALLTYPE Release() override { return Base::Release(); }

    HRESULT STDMETHODCALLTYPE GetPatternProvider(PATTERNID, IUnknown **out) override {
        *out = nullptr;
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE GetPropertyValue(PROPERTYID property, VARIANT *value) override {
        VariantInit(value);
        Held content(contentOf(window));
        switch (property) {
        case UIA_ControlTypePropertyId: *value = integer(UIA_GroupControlTypeId); break;
        case UIA_NamePropertyId: if (content) *value = text(content->name); break;
        case UIA_AutomationIdPropertyId: *value = text(L"agterm-hud"); break;
        case UIA_LocalizedControlTypePropertyId: *value = text(nt::text("shim.hud", L"HUD")); break;
        case UIA_IsKeyboardFocusablePropertyId: *value = flag(false); break;
        case UIA_IsOffscreenPropertyId: *value = flag(!IsWindowVisible(window)); break;
        default: break;
        }
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE get_HostRawElementProvider(IRawElementProviderSimple **out) override {
        return UiaHostProviderFromHwnd(window, out);
    }
    HRESULT STDMETHODCALLTYPE Navigate(NavigateDirection direction, IRawElementProviderFragment **out) override {
        *out = nullptr;
        Held content(contentOf(window));
        if (!content || !content->count) return S_OK;
        if (direction == NavigateDirection_FirstChild) *out = linkOf(window, content->generation, 0);
        else if (direction == NavigateDirection_LastChild) *out = linkOf(window, content->generation, content->count - 1);
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE GetRuntimeId(SAFEARRAY **out) override {
        *out = nullptr;
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE get_BoundingRectangle(UiaRect *out) override {
        RECT client{};
        GetClientRect(window, &client);
        *out = screenRect(window, client);
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE get_FragmentRoot(IRawElementProviderFragmentRoot **out) override {
        *out = this;
        AddRef();
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE ElementProviderFromPoint(double x, double y, IRawElementProviderFragment **out) override {
        *out = nullptr;
        Held content(contentOf(window));
        POINT point{static_cast<LONG>(x), static_cast<LONG>(y)};
        ScreenToClient(window, &point);
        for (int index = 0; content && index < content->count; ++index) {
            if (PtInRect(&content->links[index].rect, point)) { *out = linkOf(window, content->generation, index); return S_OK; }
        }
        *out = this;
        AddRef();
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE GetFocus(IRawElementProviderFragment **out) override {
        *out = nullptr;
        return S_OK;
    }
};

class LinkElement final : public Base, public IInvokeProvider, public IValueProvider {
public:
    LinkElement(HWND window, int64_t generation, int index) : Base(window), generation(generation), index(index) {}

    HRESULT STDMETHODCALLTYPE QueryInterface(REFIID id, void **out) override {
        if (id == __uuidof(IUnknown) || id == __uuidof(IRawElementProviderSimple)) *out = static_cast<IRawElementProviderSimple *>(this);
        else if (id == __uuidof(IRawElementProviderFragment)) *out = static_cast<IRawElementProviderFragment *>(this);
        else if (id == __uuidof(IInvokeProvider)) *out = static_cast<IInvokeProvider *>(this);
        else if (id == __uuidof(IValueProvider)) *out = static_cast<IValueProvider *>(this);
        else { *out = nullptr; return E_NOINTERFACE; }
        AddRef();
        return S_OK;
    }
    ULONG STDMETHODCALLTYPE AddRef() override { return Base::AddRef(); }
    ULONG STDMETHODCALLTYPE Release() override { return Base::Release(); }

    HRESULT STDMETHODCALLTYPE GetPatternProvider(PATTERNID pattern, IUnknown **out) override {
        *out = nullptr;
        Held content(contentOf(window));
        if (!content.has(generation, index)) return UIA_E_ELEMENTNOTAVAILABLE;
        if (pattern == UIA_InvokePatternId) *out = static_cast<IInvokeProvider *>(this);
        else if (pattern == UIA_ValuePatternId) *out = static_cast<IValueProvider *>(this);
        if (*out) AddRef();
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE GetPropertyValue(PROPERTYID property, VARIANT *value) override {
        VariantInit(value);
        Held content(contentOf(window));
        if (!content.has(generation, index)) return UIA_E_ELEMENTNOTAVAILABLE;
        const Link &link = content->links[index];
        switch (property) {
        case UIA_ControlTypePropertyId: *value = integer(UIA_HyperlinkControlTypeId); break;
        case UIA_NamePropertyId: *value = text(link.text); break;
        case UIA_HelpTextPropertyId: *value = text(link.target); break;
        case UIA_IsKeyboardFocusablePropertyId: *value = flag(false); break;
        case UIA_IsOffscreenPropertyId: *value = flag(!IsWindowVisible(window)); break;
        default: break;
        }
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE get_HostRawElementProvider(IRawElementProviderSimple **out) override {
        *out = nullptr;
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE Navigate(NavigateDirection direction, IRawElementProviderFragment **out) override {
        *out = nullptr;
        Held content(contentOf(window));
        if (!content.has(generation, index)) return UIA_E_ELEMENTNOTAVAILABLE;
        const int count = content->count;
        if (direction == NavigateDirection_Parent) *out = rootOf(window);
        else if (direction == NavigateDirection_NextSibling && index + 1 < count) *out = linkOf(window, generation, index + 1);
        else if (direction == NavigateDirection_PreviousSibling && index > 0) *out = linkOf(window, generation, index - 1);
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE GetRuntimeId(SAFEARRAY **out) override {
        const int id[] = {UiaAppendRuntimeId, static_cast<int>(generation & 0x7FFFFFFF), index};
        *out = SafeArrayCreateVector(VT_I4, 0, 3);
        if (!*out) return E_OUTOFMEMORY;
        for (LONG at = 0; at < 3; ++at) SafeArrayPutElement(*out, &at, const_cast<int *>(&id[at]));
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE get_BoundingRectangle(UiaRect *out) override {
        Held content(contentOf(window));
        if (!content.has(generation, index)) return UIA_E_ELEMENTNOTAVAILABLE;
        *out = screenRect(window, content->links[index].rect);
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE get_FragmentRoot(IRawElementProviderFragmentRoot **out) override {
        IRawElementProviderFragment *root = rootOf(window);
        HRESULT result = root->QueryInterface(__uuidof(IRawElementProviderFragmentRoot), reinterpret_cast<void **>(out));
        root->Release();
        return result;
    }

    HRESULT STDMETHODCALLTYPE Invoke() override {
        Held content(contentOf(window));
        if (!content.has(generation, index)) return UIA_E_ELEMENTNOTAVAILABLE;
        PostMessageW(window, NT_HUD_INVOKE, static_cast<WPARAM>(index), static_cast<LPARAM>(generation));
        return S_OK;
    }

    HRESULT STDMETHODCALLTYPE SetValue(LPCWSTR) override { return UIA_E_INVALIDOPERATION; }
    HRESULT STDMETHODCALLTYPE get_Value(BSTR *out) override {
        Held content(contentOf(window));
        if (!content.has(generation, index)) return UIA_E_ELEMENTNOTAVAILABLE;
        *out = SysAllocString(content->links[index].target);
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE get_IsReadOnly(BOOL *out) override {
        *out = TRUE;
        return S_OK;
    }

private:
    int64_t generation;
    int index;
};

IRawElementProviderFragment *rootOf(HWND window) { return static_cast<IRawElementProviderFragment *>(new Root(window)); }

IRawElementProviderFragment *linkOf(HWND window, int64_t generation, int index) {
    return static_cast<IRawElementProviderFragment *>(new LinkElement(window, generation, index));
}

}  // namespace

extern "C" void nt_hud_access_set(void *handle, const uint16_t *name, const nt_hud_link *links, int32_t count) {
    HWND window = static_cast<HWND>(handle);
    static volatile LONG64 generations = 0;
    Content *content = static_cast<Content *>(calloc(1, sizeof(Content)));
    if (!content) return;
    content->references = 1;
    content->name = wide(name);
    content->links = count > 0 ? static_cast<Link *>(calloc(count, sizeof(Link))) : nullptr;
    for (int32_t index = 0; content->links && index < count; ++index) {
        const nt_hud_link &link = links[index];
        content->links[index] = Link{wide(link.text), wide(link.target), RECT{link.rect[0], link.rect[1], link.rect[2], link.rect[3]}};
        content->count = index + 1;
    }
    content->generation = InterlockedIncrement64(&generations);
    release(swap(window, content));
    if (UiaClientsAreListening()) {
        IRawElementProviderFragment *root = rootOf(window);
        UiaRaiseStructureChangedEvent(static_cast<Root *>(root), StructureChangeType_ChildrenInvalidated, nullptr, 0);
        root->Release();
    }
}

extern "C" void nt_hud_access_drop(void *window) {
    release(swap(static_cast<HWND>(window), nullptr));
}

extern "C" int32_t nt_hud_access_target(void *window, int64_t generation, int32_t index, uint16_t *out, int32_t capacity) {
    Held content(contentOf(static_cast<HWND>(window)));
    if (!content.has(generation, index)) return 0;
    const wchar_t *target = content->links[index].target;
    const int32_t length = target ? static_cast<int32_t>(wcslen(target)) : 0;
    if (out && length && capacity >= length) memcpy(out, target, length * sizeof(wchar_t));
    return length;
}

extern "C" intptr_t nt_hud_access_object(void *handle, uintptr_t wParam, intptr_t lParam) {
    HWND window = static_cast<HWND>(handle);
    if (static_cast<long>(lParam) != UiaRootObjectId) return 0;
    Held content(contentOf(window));
    if (!content) return 0;
    IRawElementProviderFragment *root = rootOf(window);
    IRawElementProviderSimple *simple = nullptr;
    root->QueryInterface(__uuidof(IRawElementProviderSimple), reinterpret_cast<void **>(&simple));
    const LRESULT result = UiaReturnRawElementProvider(window, wParam, lParam, simple);
    simple->Release();
    root->Release();
    return result;
}
