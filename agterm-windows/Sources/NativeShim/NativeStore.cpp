#include "NativeShim.h"

#include <windows.h>
#include <roapi.h>
#include <shobjidl.h>
#include <winstring.h>
#include <windows.applicationmodel.h>
#include <windows.foundation.collections.h>
#include <windows.services.store.h>
#include <wchar.h>

// The Store's own update check and install through the WinRT ABI, as NativeToast.cpp reaches toasts. A blocking call
// for a worker thread: each operation is polled to its end, so no completion handler class is needed.

using namespace ABI::Windows::Foundation;
using namespace ABI::Windows::Foundation::Collections;
using namespace ABI::Windows::Services::Store;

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
    explicit operator bool() const { return pointer != nullptr; }
};

// completed waits for `operation` and says whether it completed, not failed or was canceled.
template <typename T> bool completed(T *operation) {
    Ref<IAsyncInfo> info;
    if (FAILED(operation->QueryInterface(__uuidof(IAsyncInfo), info.raw()))) return false;
    AsyncStatus status = AsyncStatus::Started;
    while (SUCCEEDED(info->get_Status(&status)) && status == AsyncStatus::Started) Sleep(100);
    return status == AsyncStatus::Completed;
}

int32_t storeUpdate(HWND owner, bool install, uint16_t *version, int32_t capacity) {
    Ref<IStoreContextStatics> statics;
    HSTRING name = nullptr;
    WindowsCreateString(RuntimeClass_Windows_Services_Store_StoreContext,
                        static_cast<UINT32>(wcslen(RuntimeClass_Windows_Services_Store_StoreContext)), &name);
    HRESULT found = RoGetActivationFactory(name, __uuidof(IStoreContextStatics), statics.raw());
    WindowsDeleteString(name);
    Ref<IStoreContext> context;
    if (FAILED(found) || FAILED(statics->GetDefault(context.put()))) return -1;
    // a desktop app names the window the Store's dialogs belong to
    Ref<IInitializeWithWindow> window;
    if (owner && SUCCEEDED(context->QueryInterface(__uuidof(IInitializeWithWindow), window.raw()))) window->Initialize(owner);

    Ref<IAsyncOperation<IVectorView<StorePackageUpdate *> *>> check;
    Ref<IVectorView<StorePackageUpdate *>> updates;
    if (FAILED(context->GetAppAndOptionalStorePackageUpdatesAsync(check.put())) || !completed(check.pointer) ||
        FAILED(check->GetResults(updates.put()))) {
        return -1;
    }
    UINT32 count = 0;
    if (FAILED(updates->get_Size(&count))) return -1;
    if (count == 0) return 0;
    Ref<IStorePackageUpdate> update;
    Ref<ABI::Windows::ApplicationModel::IPackage> package;
    Ref<ABI::Windows::ApplicationModel::IPackageId> id;
    ABI::Windows::ApplicationModel::PackageVersion number = {};
    if (SUCCEEDED(updates->GetAt(0, update.put())) && SUCCEEDED(update->get_Package(package.put())) &&
        SUCCEEDED(package->get_Id(id.put())) && SUCCEEDED(id->get_Version(&number)) && version && capacity > 0) {
        swprintf_s(reinterpret_cast<wchar_t *>(version), capacity, L"%u.%u.%u.%u", number.Major, number.Minor, number.Build,
                   number.Revision);
    }
    if (!install) return 1;

    Ref<IIterable<StorePackageUpdate *>> all;
    Ref<IAsyncOperationWithProgress<StorePackageUpdateResult *, StorePackageUpdateStatus>> run;
    Ref<IStorePackageUpdateResult> result;
    if (FAILED(updates->QueryInterface(__uuidof(IIterable<StorePackageUpdate *>), all.raw())) ||
        FAILED(context->RequestDownloadAndInstallStorePackageUpdatesAsync(all.pointer, run.put())) || !completed(run.pointer) ||
        FAILED(run->GetResults(result.put()))) {
        return -1;
    }
    StorePackageUpdateState state;
    if (FAILED(result->get_OverallState(&state))) return -1;
    return state == StorePackageUpdateState_Completed ? 2 : state == StorePackageUpdateState_Canceled ? 3 : -1;
}

}  // namespace

extern "C" int32_t nt_store_update(void *owner, int32_t install, uint16_t *version, int32_t capacity) {
    if (version && capacity > 0) version[0] = 0;
    HRESULT initialized = RoInitialize(RO_INIT_MULTITHREADED);
    int32_t outcome = storeUpdate(static_cast<HWND>(owner), install != 0, version, capacity);
    if (SUCCEEDED(initialized)) RoUninitialize();
    return outcome;
}
