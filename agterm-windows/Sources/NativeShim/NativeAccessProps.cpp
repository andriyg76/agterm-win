#include "NativeShim.h"

#define WIN32_LEAN_AND_MEAN
#include <windows.h>
// defines the GUIDs the headers below declare (CLSID_AccPropServices, PROPID_ACC_NAME, LiveSetting_Property_GUID) here,
// since no import library of the SDK carries them all
#include <initguid.h>
#include <oleacc.h>
#include <uiautomation.h>

// Standard controls keep their own UI Automation elements; IAccPropServices overrides one property of a control's
// element, as Microsoft documents for a Win32 static that is a live region or a button whose name says more than its text.
namespace {

IAccPropServices *services() {
    static IAccPropServices *shared = [] {
        CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);
        IAccPropServices *made = nullptr;
        CoCreateInstance(CLSID_AccPropServices, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&made));
        return made;
    }();
    return shared;
}

}  // namespace

extern "C" void nt_access_live(void *control, int32_t assertive) {
    IAccPropServices *props = services();
    if (!props || !control) return;
    VARIANT value;
    VariantInit(&value);
    value.vt = VT_I4;
    value.lVal = assertive ? Assertive : Polite;
    props->SetHwndProp(static_cast<HWND>(control), OBJID_CLIENT, CHILDID_SELF, LiveSetting_Property_GUID, value);
}

extern "C" void nt_access_live_changed(void *control) {
    if (control) NotifyWinEvent(EVENT_OBJECT_LIVEREGIONCHANGED, static_cast<HWND>(control), OBJID_CLIENT, CHILDID_SELF);
}

extern "C" void nt_access_name(void *control, const uint16_t *name) {
    IAccPropServices *props = services();
    if (!props || !control) return;
    MSAAPROPID ids[] = {PROPID_ACC_NAME};
    if (!name || !*name) {
        props->ClearHwndProps(static_cast<HWND>(control), OBJID_CLIENT, CHILDID_SELF, ids, 1);
        return;
    }
    props->SetHwndPropStr(static_cast<HWND>(control), OBJID_CLIENT, CHILDID_SELF, PROPID_ACC_NAME,
                          reinterpret_cast<LPCWSTR>(name));
}
