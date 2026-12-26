#include "NativeShim.h"

#include <windows.h>
#include <objbase.h>
#include <oleauto.h>
#include <string.h>
#include <wchar.h>


// agterm as Windows' default terminal application (#908). When a console program starts outside a terminal, the console
// host named by HKCU\Console\%%Startup DelegationConsole (OpenConsole.exe, which agterm ships) creates the class named by
// DelegationTerminal (agterm's) and calls ITerminalHandoff3::EstablishPtyHandoff, which the interface's proxy/stub
// (OpenConsoleProxy.dll, also shipped) marshals between the processes. This file is that class: a class factory
// registered from a thread of its own in the multithreaded apartment, so a handoff never waits on the UI thread, and the
// handoff itself, which makes the two pipes, keeps the terminal's ends and duplicates the handles the console host
// passes in (they close when the call returns), then hands all of it to the app's callback. The interfaces come from
// Windows Terminal's src/host/proxy/ITerminalHandoff.idl (MIT); they are declared here, since no SDK header has them.

namespace {

typedef struct TerminalStartupInfo {
    BSTR title;
    BSTR iconPath;
    LONG iconIndex;
    DWORD x, y, xSize, ySize, xCountChars, yCountChars, fillAttribute, flags;
    WORD showWindow;
} TerminalStartupInfo;

// ITerminalHandoff2: the in/out pipes are the console host's, passed in, and the startup info by value.
struct ITerminalHandoff2 : IUnknown {
    virtual HRESULT STDMETHODCALLTYPE EstablishPtyHandoff(HANDLE in, HANDLE out, HANDLE signal, HANDLE reference, HANDLE server,
                                                          HANDLE client, TerminalStartupInfo startupInfo) = 0;
};

// ITerminalHandoff3: the terminal makes the pipes and returns the console host's ends; every console host since Windows
// Terminal 1.21 calls this one.
struct ITerminalHandoff3 : IUnknown {
    virtual HRESULT STDMETHODCALLTYPE EstablishPtyHandoff(HANDLE *in, HANDLE *out, HANDLE signal, HANDLE reference, HANDLE server,
                                                          HANDLE client, const TerminalStartupInfo *startupInfo) = 0;
};

const IID IID_ITerminalHandoff2 = {0xAA6B364F, 0x4A50, 0x4176, {0x90, 0x02, 0x0A, 0xE7, 0x55, 0xE7, 0xB5, 0xEF}};
const IID IID_ITerminalHandoff3 = {0x6F23DA90, 0x15C5, 0x4203, {0x9D, 0xB0, 0x64, 0xE7, 0x3F, 0x1B, 0x1B, 0x00}};

nt_handoff_callback handoffCallback = nullptr;
void *handoffContext = nullptr;
CLSID terminalClsid = {};
HANDLE registeredEvent = nullptr;
HANDLE stopEvent = nullptr;
HANDLE refusedEvent = nullptr;
HRESULT registerResult = E_PENDING;

HANDLE duplicate(HANDLE source) {
    HANDLE copy = nullptr;
    if (!source || source == INVALID_HANDLE_VALUE) return nullptr;
    if (!DuplicateHandle(GetCurrentProcess(), source, GetCurrentProcess(), &copy, 0, FALSE, DUPLICATE_SAME_ACCESS)) return nullptr;
    return copy;
}

// deliver hands a handoff's handles to the app, which owns them from here; nothing to deliver closes them.
HRESULT deliver(HANDLE terminalInput, HANDLE terminalOutput, HANDLE signal, HANDLE reference, HANDLE server, HANDLE client,
                const TerminalStartupInfo *info) {
    HANDLE handles[] = {duplicate(signal), duplicate(reference), duplicate(server), duplicate(client)};
    if (!handoffCallback || !handles[0] || !handles[3]) {
        for (HANDLE handle : handles) if (handle) CloseHandle(handle);
        CloseHandle(terminalInput);
        CloseHandle(terminalOutput);
        if (refusedEvent) SetEvent(refusedEvent);
        return E_UNEXPECTED;
    }
    const wchar_t *title = info && info->title ? info->title : L"";
    int show = info && (info->flags & STARTF_USESHOWWINDOW) ? info->showWindow : -1;
    handoffCallback(handoffContext, terminalInput, terminalOutput, handles[0], handles[1], handles[2], handles[3],
                    reinterpret_cast<const uint16_t *>(title), show);
    return S_OK;
}

class Handoff final : public ITerminalHandoff3, public ITerminalHandoff2 {
    LONG references = 1;

public:
    // the process heap without the STL's <new>, whose header refuses an older clang than the MSVC it ships with; a null
    // from a noexcept operator new makes the new-expression null too
    static void *operator new(size_t size) noexcept { return HeapAlloc(GetProcessHeap(), 0, size); }
    static void operator delete(void *memory) noexcept { HeapFree(GetProcessHeap(), 0, memory); }
    HRESULT STDMETHODCALLTYPE QueryInterface(REFIID iid, void **object) override {
        if (!object) return E_POINTER;
        if (iid == IID_IUnknown || iid == IID_ITerminalHandoff3) {
            *object = static_cast<ITerminalHandoff3 *>(this);
        } else if (iid == IID_ITerminalHandoff2) {
            *object = static_cast<ITerminalHandoff2 *>(this);
        } else {
            *object = nullptr;
            return E_NOINTERFACE;
        }
        AddRef();
        return S_OK;
    }
    ULONG STDMETHODCALLTYPE AddRef() override { return InterlockedIncrement(&references); }
    ULONG STDMETHODCALLTYPE Release() override {
        LONG left = InterlockedDecrement(&references);
        if (!left) delete this;
        return left;
    }

    HRESULT STDMETHODCALLTYPE EstablishPtyHandoff(HANDLE *in, HANDLE *out, HANDLE signal, HANDLE reference, HANDLE server,
                                                  HANDLE client, const TerminalStartupInfo *startupInfo) override {
        if (!in || !out) return E_POINTER;
        // the console host reads `in` and writes `out`; the terminal keeps the other ends
        HANDLE inRead = nullptr, inWrite = nullptr, outRead = nullptr, outWrite = nullptr;
        if (!CreatePipe(&inRead, &inWrite, nullptr, 0)) return HRESULT_FROM_WIN32(GetLastError());
        if (!CreatePipe(&outRead, &outWrite, nullptr, 0)) {
            DWORD error = GetLastError();
            CloseHandle(inRead);
            CloseHandle(inWrite);
            return HRESULT_FROM_WIN32(error);
        }
        HRESULT result = deliver(inWrite, outRead, signal, reference, server, client, startupInfo);
        if (FAILED(result)) {
            CloseHandle(inRead);
            CloseHandle(outWrite);
            return result;
        }
        // [out, system_handle]: the marshaller duplicates these into the console host and closes them here
        *in = inRead;
        *out = outWrite;
        return S_OK;
    }

    HRESULT STDMETHODCALLTYPE EstablishPtyHandoff(HANDLE in, HANDLE out, HANDLE signal, HANDLE reference, HANDLE server, HANDLE client,
                                                  TerminalStartupInfo startupInfo) override {
        // an older console host's pipes: in is what it reads, so the terminal writes it
        HANDLE terminalInput = duplicate(in), terminalOutput = duplicate(out);
        if (!terminalInput || !terminalOutput) {
            if (terminalInput) CloseHandle(terminalInput);
            if (terminalOutput) CloseHandle(terminalOutput);
            return E_HANDLE;
        }
        return deliver(terminalInput, terminalOutput, signal, reference, server, client, &startupInfo);
    }
};

class Factory final : public IClassFactory {
public:
    HRESULT STDMETHODCALLTYPE QueryInterface(REFIID iid, void **object) override {
        if (!object) return E_POINTER;
        if (iid == IID_IUnknown || iid == IID_IClassFactory) {
            *object = static_cast<IClassFactory *>(this);
            return S_OK;
        }
        *object = nullptr;
        return E_NOINTERFACE;
    }
    ULONG STDMETHODCALLTYPE AddRef() override { return 2; }
    ULONG STDMETHODCALLTYPE Release() override { return 1; }
    HRESULT STDMETHODCALLTYPE CreateInstance(IUnknown *outer, REFIID iid, void **object) override {
        if (outer) return CLASS_E_NOAGGREGATION;
        Handoff *handoff = new Handoff();
        if (!handoff) return E_OUTOFMEMORY;
        HRESULT result = handoff->QueryInterface(iid, object);
        handoff->Release();
        return result;
    }
    HRESULT STDMETHODCALLTYPE LockServer(BOOL) override { return S_OK; }
};

Factory factory;

DWORD WINAPI serve(void *) {
    HRESULT result = CoInitializeEx(nullptr, COINIT_MULTITHREADED);
    DWORD cookie = 0;
    if (SUCCEEDED(result)) {
        result = CoRegisterClassObject(terminalClsid, &factory, CLSCTX_LOCAL_SERVER, REGCLS_MULTIPLEUSE, &cookie);
    }
    registerResult = result;
    SetEvent(registeredEvent);
    if (SUCCEEDED(result)) {
        WaitForSingleObject(stopEvent, INFINITE);
        CoRevokeClassObject(cookie);
    }
    CoUninitialize();
    return 0;
}

} // namespace

int32_t nt_defterm_listen(const uint16_t *clsid, nt_handoff_callback callback, void *context) {
    if (registeredEvent) return registerResult;
    if (FAILED(CLSIDFromString(reinterpret_cast<LPCOLESTR>(clsid), &terminalClsid))) return E_INVALIDARG;
    handoffCallback = callback;
    handoffContext = context;
    registeredEvent = CreateEventW(nullptr, TRUE, FALSE, nullptr);
    stopEvent = CreateEventW(nullptr, TRUE, FALSE, nullptr);
    HANDLE thread = CreateThread(nullptr, 0, serve, nullptr, 0, nullptr);
    if (!thread) return HRESULT_FROM_WIN32(GetLastError());
    CloseHandle(thread);
    WaitForSingleObject(registeredEvent, 10000);
    return registerResult;
}

void nt_defterm_stop(void) {
    if (stopEvent) SetEvent(stopEvent);
}

int32_t nt_defterm_refuse(const uint16_t *clsid, uint32_t wait_ms) {
    ULONGLONG start = GetTickCount64();
    refusedEvent = CreateEventW(nullptr, TRUE, FALSE, nullptr);
    // no callback: every hand-over is turned down in deliver
    if (FAILED(nt_defterm_listen(clsid, nullptr, nullptr))) return -2;
    int32_t elapsed = -1;
    if (WaitForSingleObject(refusedEvent, wait_ms) == WAIT_OBJECT_0) {
        elapsed = static_cast<int32_t>(GetTickCount64() - start);
        Sleep(200);  // the refusal's reply reaches the console host
    }
    nt_defterm_stop();
    Sleep(100);
    return elapsed;
}

uint32_t nt_windows_build(void) {
    using GetVersion = LONG(WINAPI *)(OSVERSIONINFOW *);
    OSVERSIONINFOW info{};
    info.dwOSVersionInfoSize = sizeof(info);
    auto get = reinterpret_cast<GetVersion>(GetProcAddress(GetModuleHandleW(L"ntdll.dll"), "RtlGetVersion"));
    return get && get(&info) == 0 ? info.dwBuildNumber : 0;
}
