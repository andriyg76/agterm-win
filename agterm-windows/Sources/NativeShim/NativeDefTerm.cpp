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
HRESULT registerResult = E_PENDING;

// Mode is what a hand-over gets: turned down (no app to take it), held until the app answers (nt_defterm_hold), kept for
// the app's callback that is not set yet, or delivered to it. modeLock guards the mode, the hold and the kept list; a
// held call waits outside it.
enum class Mode { refuse, hold, keep, deliver };
SRWLOCK modeLock = SRWLOCK_INIT;
Mode mode = Mode::refuse;
HANDLE arrivedEvent = nullptr;
HANDLE answeredEvent = nullptr;
bool holding = false;
bool heldHidden = false;
bool holdAnswered = false;  // the app answered the held call; decided under modeLock, as is
bool holdExpired = false;   // the held call stopped waiting first, and was turned down  // the hand-over this launch was made for asked for no window, and was turned down
wchar_t heldImage[1024] = {};

// Kept is a hand-over taken before the app's callback was set; nt_defterm_listen delivers it.
struct Kept {
    HANDLE input, output, signal, reference, server, client;
    wchar_t *title;
    int show;
    Kept *next;
};
Kept *keptFirst = nullptr;
Kept *keptLast = nullptr;

HANDLE duplicate(HANDLE source) {
    HANDLE copy = nullptr;
    if (!source || source == INVALID_HANDLE_VALUE) return nullptr;
    if (!DuplicateHandle(GetCurrentProcess(), source, GetCurrentProcess(), &copy, 0, FALSE, DUPLICATE_SAME_ACCESS)) return nullptr;
    return copy;
}

// imageOf is the program's full path, empty when the handle cannot tell: the client handle the console host passes, else
// a handle opened by its process id.
void imageOf(HANDLE process, wchar_t *out, DWORD capacity) {
    out[0] = 0;
    DWORD size = capacity;
    if (QueryFullProcessImageNameW(process, 0, out, &size)) return;
    DWORD pid = GetProcessId(process);
    HANDLE opened = pid ? OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, pid) : nullptr;
    size = capacity;
    if (!opened || !QueryFullProcessImageNameW(opened, 0, out, &size)) out[0] = 0;
    if (opened) CloseHandle(opened);
}

// isServer is whether `process` is agterm-server, whose console must never be agterm's (#948), or a program Windows would
// not name, which could be it: HandOverClient.isServer's rule, for a hand-over to an agterm already running or starting,
// which answers on this thread.
bool isServer(HANDLE process) {
    wchar_t path[1024];
    imageOf(process, path, sizeof(path) / sizeof(path[0]));
    if (!path[0]) return true;
    const wchar_t *name = path;
    for (const wchar_t *c = path; *c; c++) if (*c == L'\\' || *c == L'/') name = c + 1;
    return _wcsicmp(name, L"agterm-server.exe") == 0;
}

wchar_t *copyTitle(const wchar_t *title) {
    size_t length = wcslen(title);
    auto copy = static_cast<wchar_t *>(HeapAlloc(GetProcessHeap(), 0, (length + 1) * sizeof(wchar_t)));
    if (copy) memcpy(copy, title, (length + 1) * sizeof(wchar_t));
    return copy;
}

void closeAll(HANDLE *handles, size_t count) {
    for (size_t i = 0; i < count; i++) if (handles[i]) CloseHandle(handles[i]);
}

// deliver hands a handoff's handles to the app, which owns them from here; a hand-over turned down closes them.
HRESULT deliver(HANDLE terminalInput, HANDLE terminalOutput, HANDLE signal, HANDLE reference, HANDLE server, HANDLE client,
                const TerminalStartupInfo *info) {
    HANDLE handles[] = {duplicate(signal), duplicate(reference), duplicate(server), duplicate(client)};
    const wchar_t *title = info && info->title ? info->title : L"";
    int show = info && (info->flags & STARTF_USESHOWWINDOW) ? info->showWindow : -1;
    Mode now = Mode::refuse;
    // a program that asked for no window (a scheduled task's, an updater's) stays in Windows' own hidden console, as it
    // would without a default terminal: a pane would show what was meant to be hidden, and agterm's window would come up
    bool hidden = info && (info->flags & STARTF_USESHOWWINDOW) && info->showWindow == SW_HIDE;
    if (hidden) {
        AcquireSRWLockExclusive(&modeLock);
        bool started = mode == Mode::hold && !holding && !heldHidden;
        if (started) heldHidden = true;
        ReleaseSRWLockExclusive(&modeLock);
        if (started) SetEvent(arrivedEvent);
    } else if (handles[0] && handles[3]) {
        bool serverClient = isServer(handles[3]);
        AcquireSRWLockExclusive(&modeLock);
        now = mode;
        if (now == Mode::hold && !holding && !heldHidden) {
            // the hand-over that started this process: the app decides, from its program, whether to take it
            holding = true;
            imageOf(handles[3], heldImage, sizeof(heldImage) / sizeof(heldImage[0]));
            ReleaseSRWLockExclusive(&modeLock);
            SetEvent(arrivedEvent);
            WaitForSingleObject(answeredEvent, 15000);
            AcquireSRWLockExclusive(&modeLock);
            holding = false;
            // whichever came first under the lock decides: the app's answer, or the wait running out
            if (!holdAnswered) holdExpired = true;
            now = holdAnswered ? mode : Mode::refuse;
        } else if (now == Mode::hold) {
            now = Mode::refuse;  // one hand-over is held at a time, and none after a hidden one ended this launch
        }
        // past the held one, agterm-server's console is turned down here: by an agterm already running, or one starting
        if ((now == Mode::keep || now == Mode::deliver) && serverClient) now = Mode::refuse;
        if (now == Mode::keep) {
            auto kept = static_cast<Kept *>(HeapAlloc(GetProcessHeap(), HEAP_ZERO_MEMORY, sizeof(Kept)));
            wchar_t *titleCopy = kept ? copyTitle(title) : nullptr;
            if (kept && titleCopy) {
                *kept = {terminalInput, terminalOutput, handles[0], handles[1], handles[2], handles[3], titleCopy, show, nullptr};
                if (keptLast) keptLast->next = kept; else keptFirst = kept;
                keptLast = kept;
                ReleaseSRWLockExclusive(&modeLock);
                return S_OK;
            }
            if (kept) HeapFree(GetProcessHeap(), 0, kept);
            now = Mode::refuse;
        }
        ReleaseSRWLockExclusive(&modeLock);
    }
    if (now != Mode::deliver || !handoffCallback) {
        closeAll(handles, 4);
        CloseHandle(terminalInput);
        CloseHandle(terminalOutput);
        return E_UNEXPECTED;
    }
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

namespace {

// registerClass registers agterm's class from a thread of its own, once.
HRESULT registerClass(const uint16_t *clsid) {
    if (registeredEvent) return registerResult;
    if (FAILED(CLSIDFromString(reinterpret_cast<LPCOLESTR>(clsid), &terminalClsid))) return E_INVALIDARG;
    registeredEvent = CreateEventW(nullptr, TRUE, FALSE, nullptr);
    stopEvent = CreateEventW(nullptr, TRUE, FALSE, nullptr);
    HANDLE thread = CreateThread(nullptr, 0, serve, nullptr, 0, nullptr);
    if (!thread) return HRESULT_FROM_WIN32(GetLastError());
    CloseHandle(thread);
    WaitForSingleObject(registeredEvent, 10000);
    return registerResult;
}

} // namespace

int32_t nt_defterm_listen(const uint16_t *clsid, nt_handoff_callback callback, void *context) {
    Kept *kept = nullptr;
    AcquireSRWLockExclusive(&modeLock);
    if (callback) {
        handoffCallback = callback;
        handoffContext = context;
        mode = Mode::deliver;
        kept = keptFirst;
        keptFirst = keptLast = nullptr;
    }
    ReleaseSRWLockExclusive(&modeLock);
    // the hand-overs taken while the app was starting, in the order they came
    while (kept) {
        Kept *next = kept->next;
        handoffCallback(handoffContext, kept->input, kept->output, kept->signal, kept->reference, kept->server, kept->client,
                        reinterpret_cast<const uint16_t *>(kept->title), kept->show);
        HeapFree(GetProcessHeap(), 0, kept->title);
        HeapFree(GetProcessHeap(), 0, kept);
        kept = next;
    }
    return registerClass(clsid);
}

void nt_defterm_stop(void) {
    if (stopEvent) SetEvent(stopEvent);
}

int32_t nt_defterm_hold(const uint16_t *clsid, uint32_t wait_ms, uint16_t *image, int32_t capacity) {
    arrivedEvent = CreateEventW(nullptr, TRUE, FALSE, nullptr);
    answeredEvent = CreateEventW(nullptr, TRUE, FALSE, nullptr);
    AcquireSRWLockExclusive(&modeLock);
    mode = Mode::hold;
    ReleaseSRWLockExclusive(&modeLock);
    if (FAILED(registerClass(clsid))) return -2;
    bool arrived = WaitForSingleObject(arrivedEvent, wait_ms) == WAIT_OBJECT_0;
    AcquireSRWLockExclusive(&modeLock);
    // one that came just as the wait ended is held all the same
    arrived = arrived || holding || heldHidden;
    if (heldHidden) {
        // turned down already: this launch has nothing to show
        mode = Mode::refuse;
        ReleaseSRWLockExclusive(&modeLock);
        Sleep(200);  // the refusal's reply reaches the console host
        nt_defterm_stop();
        return -3;
    }
    if (!arrived) {
        // none came: this launch has nothing to serve, and a later one is turned down unseen, never taken unchecked
        mode = Mode::refuse;
        ReleaseSRWLockExclusive(&modeLock);
        nt_defterm_stop();
        return -1;
    }
    int32_t length = static_cast<int32_t>(wcslen(heldImage));
    if (image && capacity > length) memcpy(image, heldImage, (length + 1) * sizeof(wchar_t));
    ReleaseSRWLockExclusive(&modeLock);
    return length;
}

int32_t nt_defterm_answer(int32_t take) {
    AcquireSRWLockExclusive(&modeLock);
    bool expired = holdExpired;
    if (!expired) holdAnswered = true;
    mode = take && !expired ? (handoffCallback ? Mode::deliver : Mode::keep) : Mode::refuse;
    ReleaseSRWLockExclusive(&modeLock);
    if (answeredEvent) SetEvent(answeredEvent);
    if (!take || expired) {
        Sleep(200);  // the refusal's reply reaches the console host
        nt_defterm_stop();
    }
    return expired ? 0 : 1;
}

uint32_t nt_windows_build(void) {
    using GetVersion = LONG(WINAPI *)(OSVERSIONINFOW *);
    OSVERSIONINFOW info{};
    info.dwOSVersionInfoSize = sizeof(info);
    auto get = reinterpret_cast<GetVersion>(GetProcAddress(GetModuleHandleW(L"ntdll.dll"), "RtlGetVersion"));
    return get && get(&info) == 0 ? info.dwBuildNumber : 0;
}
