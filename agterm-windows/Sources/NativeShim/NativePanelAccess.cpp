#include "NativeShim.h"

#include <windows.h>
#include <ole2.h>
#include <uiautomation.h>

#include <stdlib.h>
#include <string.h>

// An ask panel in UI Automation: the panel paints everything but its text fields, so it publishes what it shows as
// elements a screen reader reads and acts on. No C++ standard library here: the hosted MSVC STL refuses Swift's Clang
// (STL1000).

#ifndef UIA_IsDialogPropertyId
#define UIA_IsDialogPropertyId 30174
#endif

namespace {

wchar_t *wide(const uint16_t *value) {
    const wchar_t *from = value ? reinterpret_cast<const wchar_t *>(value) : L"";
    const size_t size = (wcslen(from) + 1) * sizeof(wchar_t);
    wchar_t *copy = static_cast<wchar_t *>(malloc(size));
    if (copy) memcpy(copy, from, size);
    return copy;
}

struct Element {
    int kind, parent;
    wchar_t *name, *value, *accessKey;
    RECT rect;
    bool on, enabled;
};

// Content is one published state, immutable and shared by reference: UI Automation may call a provider off the UI
// thread, which sets and drops the content, so every read holds its own reference.
struct Content {
    LONG references;
    wchar_t *name;
    Element *elements;
    int count, focus;
    int64_t generation;
};

void release(Content *content) {
    if (!content || InterlockedDecrement(&content->references)) return;
    for (int index = 0; index < content->count; ++index) {
        free(content->elements[index].name);
        free(content->elements[index].value);
        free(content->elements[index].accessKey);
    }
    free(content->elements);
    free(content->name);
    free(content);
}

class Held {
public:
    explicit Held(Content *content = nullptr) : content(content) {}
    ~Held() { release(content); }
    Held(const Held &) = delete;
    Held &operator=(const Held &) = delete;
    Content *operator->() const { return content; }
    Content *get() const { return content; }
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

// child is the first (or, `last`, the last) element whose parent is `parent`, -1 when there is none.
int child(const Content *content, int parent, bool last) {
    int found = -1;
    for (int index = parent + 1; index < content->count; ++index) {
        if (content->elements[index].parent != parent) continue;
        found = index;
        if (!last) break;
    }
    return found;
}

// sibling is the next (or, `back`, the previous) element of `index`'s parent, -1 at either end.
int sibling(const Content *content, int index, bool back) {
    const int parent = content->elements[index].parent;
    for (int at = index + (back ? -1 : 1); at > parent && at < content->count; at += back ? -1 : 1) {
        if (content->elements[at].parent == parent) return at;
    }
    return -1;
}

IRawElementProviderFragment *rootOf(HWND window);
IRawElementProviderFragment *elementOf(HWND window, int64_t generation, int index);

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
    HRESULT STDMETHODCALLTYPE SetFocus() override {
        ::SetFocus(window);
        return S_OK;
    }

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
        case UIA_ControlTypePropertyId: *value = integer(UIA_WindowControlTypeId); break;
        case UIA_NamePropertyId: if (content) *value = text(content->name); break;
        case UIA_AutomationIdPropertyId: *value = text(L"agterm-ask"); break;
        case UIA_IsDialogPropertyId: *value = flag(true); break;
        case UIA_IsKeyboardFocusablePropertyId: *value = flag(true); break;
        case UIA_HasKeyboardFocusPropertyId: *value = flag(::GetFocus() == window && content && content->focus < 0); break;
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
        if (!content) return S_OK;
        int index = -1;
        if (direction == NavigateDirection_FirstChild) index = child(content.get(), -1, false);
        else if (direction == NavigateDirection_LastChild) index = child(content.get(), -1, true);
        if (index >= 0) *out = elementOf(window, content->generation, index);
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
        // the last match is the innermost: a group's members follow it
        for (int index = content ? content->count - 1 : -1; index >= 0; --index) {
            if (PtInRect(&content->elements[index].rect, point)) { *out = elementOf(window, content->generation, index); return S_OK; }
        }
        *out = this;
        AddRef();
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE GetFocus(IRawElementProviderFragment **out) override {
        *out = nullptr;
        Held content(contentOf(window));
        if (content && content->focus >= 0 && content->focus < content->count) *out = elementOf(window, content->generation, content->focus);
        return S_OK;
    }
};

class Item final : public Base, public IInvokeProvider, public IToggleProvider, public ISelectionItemProvider, public IValueProvider {
public:
    Item(HWND window, int64_t generation, int index) : Base(window), generation(generation), index(index) {}

    HRESULT STDMETHODCALLTYPE QueryInterface(REFIID id, void **out) override {
        if (id == __uuidof(IUnknown) || id == __uuidof(IRawElementProviderSimple)) *out = static_cast<IRawElementProviderSimple *>(this);
        else if (id == __uuidof(IRawElementProviderFragment)) *out = static_cast<IRawElementProviderFragment *>(this);
        else if (id == __uuidof(IInvokeProvider)) *out = static_cast<IInvokeProvider *>(this);
        else if (id == __uuidof(IToggleProvider)) *out = static_cast<IToggleProvider *>(this);
        else if (id == __uuidof(ISelectionItemProvider)) *out = static_cast<ISelectionItemProvider *>(this);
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
        switch (content->elements[index].kind) {
        case NT_PANEL_BUTTON: if (pattern == UIA_InvokePatternId) *out = static_cast<IInvokeProvider *>(this); break;
        case NT_PANEL_CHECK: if (pattern == UIA_TogglePatternId) *out = static_cast<IToggleProvider *>(this); break;
        case NT_PANEL_RADIO: if (pattern == UIA_SelectionItemPatternId) *out = static_cast<ISelectionItemProvider *>(this); break;
        case NT_PANEL_COMBO: if (pattern == UIA_ValuePatternId) *out = static_cast<IValueProvider *>(this); break;
        default: break;
        }
        if (*out) AddRef();
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE GetPropertyValue(PROPERTYID property, VARIANT *value) override {
        VariantInit(value);
        Held content(contentOf(window));
        if (!content.has(generation, index)) return UIA_E_ELEMENTNOTAVAILABLE;
        const Element &element = content->elements[index];
        const bool focusable = element.kind != NT_PANEL_TEXT && element.kind != NT_PANEL_GROUP;
        switch (property) {
        case UIA_ControlTypePropertyId: *value = integer(controlType(element.kind)); break;
        case UIA_NamePropertyId: *value = text(element.name); break;
        case UIA_HelpTextPropertyId: if (element.kind != NT_PANEL_COMBO && element.value) *value = text(element.value); break;
        case UIA_AccessKeyPropertyId: if (element.accessKey && *element.accessKey) *value = text(element.accessKey); break;
        case UIA_IsEnabledPropertyId: *value = flag(element.enabled); break;
        case UIA_IsKeyboardFocusablePropertyId: *value = flag(focusable && element.enabled); break;
        case UIA_HasKeyboardFocusPropertyId: *value = flag(::GetFocus() == window && content->focus == index); break;
        case UIA_IsContentElementPropertyId:
        case UIA_IsControlElementPropertyId: *value = flag(true); break;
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
        const int parent = content->elements[index].parent;
        int to = -1;
        switch (direction) {
        case NavigateDirection_Parent:
            if (parent < 0) { *out = rootOf(window); return S_OK; }
            to = parent;
            break;
        case NavigateDirection_NextSibling: to = sibling(content.get(), index, false); break;
        case NavigateDirection_PreviousSibling: to = sibling(content.get(), index, true); break;
        case NavigateDirection_FirstChild: to = child(content.get(), index, false); break;
        case NavigateDirection_LastChild: to = child(content.get(), index, true); break;
        default: break;
        }
        if (to >= 0) *out = elementOf(window, generation, to);
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE GetRuntimeId(SAFEARRAY **out) override {
        // the element's index, not its generation: a toggle republishes the panel, and the element stays the same one
        const int id[] = {UiaAppendRuntimeId, index};
        *out = SafeArrayCreateVector(VT_I4, 0, 2);
        if (!*out) return E_OUTOFMEMORY;
        for (LONG at = 0; at < 2; ++at) SafeArrayPutElement(*out, &at, const_cast<int *>(&id[at]));
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE get_BoundingRectangle(UiaRect *out) override {
        Held content(contentOf(window));
        if (!content.has(generation, index)) return UIA_E_ELEMENTNOTAVAILABLE;
        *out = screenRect(window, content->elements[index].rect);
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE get_FragmentRoot(IRawElementProviderFragmentRoot **out) override {
        IRawElementProviderFragment *root = rootOf(window);
        HRESULT result = root->QueryInterface(__uuidof(IRawElementProviderFragmentRoot), reinterpret_cast<void **>(out));
        root->Release();
        return result;
    }

    HRESULT STDMETHODCALLTYPE Invoke() override { return act(); }
    HRESULT STDMETHODCALLTYPE Toggle() override { return act(); }
    HRESULT STDMETHODCALLTYPE get_ToggleState(ToggleState *out) override {
        Held content(contentOf(window));
        if (!content.has(generation, index)) return UIA_E_ELEMENTNOTAVAILABLE;
        *out = content->elements[index].on ? ToggleState_On : ToggleState_Off;
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE Select() override { return act(); }
    HRESULT STDMETHODCALLTYPE AddToSelection() override { return UIA_E_INVALIDOPERATION; }
    HRESULT STDMETHODCALLTYPE RemoveFromSelection() override { return UIA_E_INVALIDOPERATION; }
    HRESULT STDMETHODCALLTYPE get_IsSelected(BOOL *out) override {
        Held content(contentOf(window));
        if (!content.has(generation, index)) return UIA_E_ELEMENTNOTAVAILABLE;
        *out = content->elements[index].on;
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE get_SelectionContainer(IRawElementProviderSimple **out) override {
        *out = nullptr;
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE SetValue(LPCWSTR) override { return UIA_E_INVALIDOPERATION; }
    HRESULT STDMETHODCALLTYPE get_Value(BSTR *out) override {
        Held content(contentOf(window));
        if (!content.has(generation, index)) return UIA_E_ELEMENTNOTAVAILABLE;
        *out = SysAllocString(content->elements[index].value ? content->elements[index].value : L"");
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE get_IsReadOnly(BOOL *out) override {
        *out = TRUE;
        return S_OK;
    }

private:
    static int controlType(int kind) {
        switch (kind) {
        case NT_PANEL_BUTTON: return UIA_ButtonControlTypeId;
        case NT_PANEL_CHECK: return UIA_CheckBoxControlTypeId;
        case NT_PANEL_RADIO: return UIA_RadioButtonControlTypeId;
        case NT_PANEL_GROUP: return UIA_GroupControlTypeId;
        case NT_PANEL_COMBO: return UIA_ComboBoxControlTypeId;
        default: return UIA_TextControlTypeId;
        }
    }

    HRESULT act() {
        Held content(contentOf(window));
        if (!content.has(generation, index)) return UIA_E_ELEMENTNOTAVAILABLE;
        if (!content->elements[index].enabled) return UIA_E_ELEMENTNOTENABLED;
        PostMessageW(window, NT_PANEL_ACT, static_cast<WPARAM>(index), static_cast<LPARAM>(generation));
        return S_OK;
    }

    int64_t generation;
    int index;
};

IRawElementProviderFragment *rootOf(HWND window) { return static_cast<IRawElementProviderFragment *>(new Root(window)); }

IRawElementProviderFragment *elementOf(HWND window, int64_t generation, int index) {
    return static_cast<IRawElementProviderFragment *>(new Item(window, generation, index));
}

// announce raises what changed from `before` to `after`: the tree when its shape changed, a check's or radio's state, a
// list's value, and the focus when the keyboard moved to another element.
void announce(HWND window, const Content *before, const Content *after) {
    bool sameShape = before && before->count == after->count;
    for (int index = 0; sameShape && index < after->count; ++index) {
        sameShape = before->elements[index].kind == after->elements[index].kind && before->elements[index].parent == after->elements[index].parent;
    }
    if (!sameShape) {
        IRawElementProviderFragment *root = rootOf(window);
        UiaRaiseStructureChangedEvent(static_cast<Root *>(root), StructureChangeType_ChildrenInvalidated, nullptr, 0);
        root->Release();
    }
    for (int index = 0; sameShape && index < after->count; ++index) {
        const Element &was = before->elements[index], &now = after->elements[index];
        IRawElementProviderFragment *element = elementOf(window, after->generation, index);
        IRawElementProviderSimple *simple = static_cast<Item *>(element);
        if (now.kind == NT_PANEL_CHECK && was.on != now.on) {
            VARIANT old = integer(was.on ? ToggleState_On : ToggleState_Off), current = integer(now.on ? ToggleState_On : ToggleState_Off);
            UiaRaiseAutomationPropertyChangedEvent(simple, UIA_ToggleToggleStatePropertyId, old, current);
        } else if (now.kind == NT_PANEL_RADIO && !was.on && now.on) {
            UiaRaiseAutomationEvent(simple, UIA_SelectionItem_ElementSelectedEventId);
        } else if (now.kind == NT_PANEL_COMBO && wcscmp(was.value ? was.value : L"", now.value ? now.value : L"")) {
            VARIANT old = text(was.value ? was.value : L""), current = text(now.value ? now.value : L"");
            UiaRaiseAutomationPropertyChangedEvent(simple, UIA_ValueValuePropertyId, old, current);
            VariantClear(&old);
            VariantClear(&current);
        }
        element->Release();
    }
    if (after->focus >= 0 && after->focus < after->count && GetFocus() == window && (!sameShape || before->focus != after->focus)) {
        IRawElementProviderFragment *element = elementOf(window, after->generation, after->focus);
        UiaRaiseAutomationEvent(static_cast<Item *>(element), UIA_AutomationFocusChangedEventId);
        element->Release();
    }
}

}  // namespace

extern "C" int64_t nt_panel_access_set(void *handle, const uint16_t *name, const nt_panel_element *elements, int32_t count, int32_t focus) {
    HWND window = static_cast<HWND>(handle);
    static volatile LONG64 generations = 0;
    Content *content = static_cast<Content *>(calloc(1, sizeof(Content)));
    if (!content) return 0;
    content->references = 1;
    content->name = wide(name);
    content->elements = count > 0 ? static_cast<Element *>(calloc(count, sizeof(Element))) : nullptr;
    for (int32_t index = 0; content->elements && index < count; ++index) {
        const nt_panel_element &from = elements[index];
        content->elements[index] = Element{from.kind, from.parent < index ? from.parent : -1, wide(from.name),
                                           from.value ? wide(from.value) : nullptr, from.access_key ? wide(from.access_key) : nullptr,
                                           RECT{from.rect[0], from.rect[1], from.rect[2], from.rect[3]}, from.on != 0, from.enabled != 0};
        content->count = index + 1;
    }
    content->focus = focus < content->count ? focus : -1;
    content->generation = InterlockedIncrement64(&generations);
    const int64_t generation = content->generation;
    Content *previous = swap(window, content);
    if (UiaClientsAreListening()) {
        Held after(contentOf(window));
        if (after) announce(window, previous, after.get());
    }
    release(previous);
    return generation;
}

extern "C" void nt_panel_access_notify(void *handle, const uint16_t *text) {
    HWND window = static_cast<HWND>(handle);
    if (!text || !UiaClientsAreListening()) return;
    Held content(contentOf(window));
    if (!content) return;
    IRawElementProviderFragment *root = rootOf(window);
    BSTR spoken = SysAllocString(reinterpret_cast<const wchar_t *>(text));
    BSTR activity = SysAllocString(L"agterm.panel");
    UiaRaiseNotificationEvent(static_cast<Root *>(root), NotificationKind_Other, NotificationProcessing_ImportantMostRecent, spoken, activity);
    SysFreeString(spoken);
    SysFreeString(activity);
    root->Release();
}

extern "C" void nt_panel_access_drop(void *window) {
    release(swap(static_cast<HWND>(window), nullptr));
}

extern "C" intptr_t nt_panel_access_object(void *handle, uintptr_t wParam, intptr_t lParam) {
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
