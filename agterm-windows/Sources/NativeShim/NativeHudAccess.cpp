#include "NativeShim.h"

#include <windows.h>
#include <ole2.h>
#include <uiautomation.h>

#include <string.h>

#include <map>
#include <string>
#include <vector>

// A HUD panel in UI Automation: a group named by the text it shows, holding its links as hyperlinks whose Invoke posts
// NT_HUD_INVOKE to the panel, so a screen reader reaches what Ctrl+click reaches. The panel never takes the keyboard.

namespace {

struct Link {
    std::wstring text, target;
    RECT rect;
};

struct Content {
    std::wstring name;
    std::vector<Link> links;
    int64_t generation = 0;
};

// UI Automation may call a provider off the UI thread, which sets and drops the content; every read takes a copy.
std::map<HWND, Content> contents;
SRWLOCK lock = SRWLOCK_INIT;

VARIANT text(const std::wstring &value) {
    VARIANT result;
    VariantInit(&result);
    result.vt = VT_BSTR;
    result.bstrVal = SysAllocString(value.c_str());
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

bool contentOf(HWND window, Content &out) {
    if (!IsWindow(window)) return false;
    AcquireSRWLockShared(&lock);
    auto found = contents.find(window);
    const bool has = found != contents.end();
    if (has) out = found->second;
    ReleaseSRWLockShared(&lock);
    return has;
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
        Content content;
        const bool has = contentOf(window, content);
        switch (property) {
        case UIA_ControlTypePropertyId: *value = integer(UIA_GroupControlTypeId); break;
        case UIA_NamePropertyId: if (has) *value = text(content.name); break;
        case UIA_AutomationIdPropertyId: *value = text(L"agterm-hud"); break;
        case UIA_LocalizedControlTypePropertyId: *value = text(L"HUD"); break;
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
        Content content;
        if (!contentOf(window, content) || content.links.empty()) return S_OK;
        if (direction == NavigateDirection_FirstChild) *out = linkOf(window, content.generation, 0);
        else if (direction == NavigateDirection_LastChild) *out = linkOf(window, content.generation, static_cast<int>(content.links.size()) - 1);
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
        Content content;
        contentOf(window, content);
        POINT point{static_cast<LONG>(x), static_cast<LONG>(y)};
        ScreenToClient(window, &point);
        for (size_t index = 0; index < content.links.size(); ++index) {
            if (PtInRect(&content.links[index].rect, point)) { *out = linkOf(window, content.generation, static_cast<int>(index)); return S_OK; }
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
        Link link;
        if (!find(link)) return UIA_E_ELEMENTNOTAVAILABLE;
        if (pattern == UIA_InvokePatternId) *out = static_cast<IInvokeProvider *>(this);
        else if (pattern == UIA_ValuePatternId) *out = static_cast<IValueProvider *>(this);
        if (*out) AddRef();
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE GetPropertyValue(PROPERTYID property, VARIANT *value) override {
        VariantInit(value);
        Link link;
        if (!find(link)) return UIA_E_ELEMENTNOTAVAILABLE;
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
        Content content;
        if (!contentOf(window, content) || content.generation != generation || index >= static_cast<int>(content.links.size())) {
            return UIA_E_ELEMENTNOTAVAILABLE;
        }
        const int count = static_cast<int>(content.links.size());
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
        Link link;
        if (!find(link)) return UIA_E_ELEMENTNOTAVAILABLE;
        *out = screenRect(window, link.rect);
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE get_FragmentRoot(IRawElementProviderFragmentRoot **out) override {
        IRawElementProviderFragment *root = rootOf(window);
        HRESULT result = root->QueryInterface(__uuidof(IRawElementProviderFragmentRoot), reinterpret_cast<void **>(out));
        root->Release();
        return result;
    }

    HRESULT STDMETHODCALLTYPE Invoke() override {
        Link link;
        if (!find(link)) return UIA_E_ELEMENTNOTAVAILABLE;
        PostMessageW(window, NT_HUD_INVOKE, static_cast<WPARAM>(index), static_cast<LPARAM>(generation));
        return S_OK;
    }

    HRESULT STDMETHODCALLTYPE SetValue(LPCWSTR) override { return UIA_E_INVALIDOPERATION; }
    HRESULT STDMETHODCALLTYPE get_Value(BSTR *out) override {
        Link link;
        if (!find(link)) return UIA_E_ELEMENTNOTAVAILABLE;
        *out = SysAllocString(link.target.c_str());
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE get_IsReadOnly(BOOL *out) override {
        *out = TRUE;
        return S_OK;
    }

private:
    bool find(Link &out) const {
        Content content;
        if (!contentOf(window, content) || content.generation != generation || index >= static_cast<int>(content.links.size())) return false;
        out = content.links[index];
        return true;
    }

    int64_t generation;
    int index;
};

IRawElementProviderFragment *rootOf(HWND window) { return static_cast<IRawElementProviderFragment *>(new Root(window)); }

IRawElementProviderFragment *linkOf(HWND window, int64_t generation, int index) {
    return static_cast<IRawElementProviderFragment *>(new LinkElement(window, generation, index));
}

std::wstring wide(const uint16_t *value) { return value ? std::wstring(reinterpret_cast<const wchar_t *>(value)) : std::wstring(); }

}  // namespace

extern "C" void nt_hud_access_set(void *handle, const uint16_t *name, const nt_hud_link *links, int32_t count) {
    HWND window = static_cast<HWND>(handle);
    static int64_t generations = 0;
    Content content;
    content.name = wide(name);
    for (int32_t index = 0; index < count; ++index) {
        const nt_hud_link &link = links[index];
        content.links.push_back({wide(link.text), wide(link.target), RECT{link.rect[0], link.rect[1], link.rect[2], link.rect[3]}});
    }
    AcquireSRWLockExclusive(&lock);
    content.generation = ++generations;
    contents[window] = std::move(content);
    ReleaseSRWLockExclusive(&lock);
    if (UiaClientsAreListening()) {
        IRawElementProviderFragment *root = rootOf(window);
        UiaRaiseStructureChangedEvent(static_cast<Root *>(root), StructureChangeType_ChildrenInvalidated, nullptr, 0);
        root->Release();
    }
}

extern "C" void nt_hud_access_drop(void *window) {
    AcquireSRWLockExclusive(&lock);
    contents.erase(static_cast<HWND>(window));
    ReleaseSRWLockExclusive(&lock);
}

extern "C" int32_t nt_hud_access_target(void *window, int64_t generation, int32_t index, uint16_t *out, int32_t capacity) {
    Content content;
    if (!contentOf(static_cast<HWND>(window), content) || content.generation != generation || index < 0 ||
        index >= static_cast<int32_t>(content.links.size())) {
        return 0;
    }
    const std::wstring &target = content.links[index].target;
    const int32_t length = static_cast<int32_t>(target.size());
    if (out && capacity >= length) memcpy(out, target.data(), target.size() * sizeof(wchar_t));
    return length;
}

extern "C" intptr_t nt_hud_access_object(void *handle, uintptr_t wParam, intptr_t lParam) {
    HWND window = static_cast<HWND>(handle);
    Content content;
    if (static_cast<long>(lParam) != UiaRootObjectId || !contentOf(window, content)) return 0;
    IRawElementProviderFragment *root = rootOf(window);
    IRawElementProviderSimple *simple = nullptr;
    root->QueryInterface(__uuidof(IRawElementProviderSimple), reinterpret_cast<void **>(&simple));
    const LRESULT result = UiaReturnRawElementProvider(window, wParam, lParam, simple);
    simple->Release();
    root->Release();
    return result;
}
