// The pipe agterm-askpass.exe asks on (#588): `\\.\pipe\agterm-askpass-<pid>-<random>`, open to this user only and to
// local clients only, first instance ours, so no other program serves the name. A client is answered only when its image
// is the helper beside agterm.exe, the same file by volume and file id, so a path spelled with / or an 8.3 name, another
// case, a \\?\ prefix or a subst drive still matches; a refused client is reported with both paths. Its parent (ssh, or the WSL interop process that stands for it) is who asks, told apart by its pid and creation time, as Windows soon gives a gone ssh's pid to another. Each
// question gets a thread that waits for the reply and tells agterm when the helper went away first. No STL.
#include "NativeShim.h"

#define NOMINMAX
#include <windows.h>
#include <bcrypt.h>
#include <sddl.h>
#include <tlhelp32.h>
#include <appmodel.h>

namespace {
constexpr DWORD requestLimit = 16 * 1024;

struct Server {
    wchar_t name[96];
    wchar_t helper[MAX_PATH];
    nt_askpass_fn ask;
    nt_askpass_gone_fn gone;
    nt_askpass_refused_fn refused;
    void *context;
    BY_HANDLE_FILE_INFORMATION identity;
    SECURITY_ATTRIBUTES attributes;
    HANDLE first;
};

struct Connection {
    Server *server;
    HANDLE pipe;
    HANDLE process;
    HANDLE replied;
    LONG answered;
};

HANDLE instance(Server *server, bool first) {
    DWORD open = PIPE_ACCESS_DUPLEX | (first ? FILE_FLAG_FIRST_PIPE_INSTANCE : 0);
    DWORD mode = PIPE_TYPE_BYTE | PIPE_READMODE_BYTE | PIPE_WAIT | PIPE_REJECT_REMOTE_CLIENTS;
    return CreateNamedPipeW(server->name, open, mode, PIPE_UNLIMITED_INSTANCES, 4096, requestLimit, 0, &server->attributes);
}

uint32_t parentOf(DWORD pid) {
    HANDLE snapshot = CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0);
    if (snapshot == INVALID_HANDLE_VALUE) return 0;
    PROCESSENTRY32W entry = {};
    entry.dwSize = sizeof(entry);
    uint32_t parent = 0;
    for (BOOL more = Process32FirstW(snapshot, &entry); more; more = Process32NextW(snapshot, &entry)) {
        if (entry.th32ProcessID == pid) {
            parent = entry.th32ParentProcessID;
            break;
        }
    }
    CloseHandle(snapshot);
    return parent;
}

// askerOf is who asks for client `pid`: its parent's pid with the parent's creation time folded in, so a later process
// that got the same pid is another asker; the pid alone when the parent is already gone.
uint64_t askerOf(DWORD pid) {
    DWORD parent = parentOf(pid);
    if (!parent) return 0;
    HANDLE process = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, parent);
    if (!process) return parent;
    FILETIME created = {}, exited = {}, kernel = {}, user = {};
    BOOL timed = GetProcessTimes(process, &created, &exited, &kernel, &user);
    CloseHandle(process);
    if (!timed) return parent;
    uint64_t ticks = (static_cast<uint64_t>(created.dwHighDateTime) << 32) | created.dwLowDateTime;
    return ticks ^ (static_cast<uint64_t>(parent) << 32);
}

bool identify(const wchar_t *path, BY_HANDLE_FILE_INFORMATION *identity) {
    HANDLE file = CreateFileW(path, FILE_READ_ATTRIBUTES, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, nullptr,
                              OPEN_EXISTING, FILE_FLAG_BACKUP_SEMANTICS, nullptr);
    if (file == INVALID_HANDLE_VALUE) return false;
    BOOL ok = GetFileInformationByHandle(file, identity);
    CloseHandle(file);
    return ok != FALSE;
}

void refuse(Server *server, const wchar_t *image, const wchar_t *why) {
    if (!server->refused) return;
    server->refused(server->context, reinterpret_cast<const uint16_t *>(image ? image : L""),
                    reinterpret_cast<const uint16_t *>(server->helper), reinterpret_cast<const uint16_t *>(why));
}

// isHelper is whether `process` runs the helper file this server expects; when not, `refused` hears why.
bool isHelper(Server *server, HANDLE process) {
    wchar_t image[MAX_PATH * 2];
    DWORD length = MAX_PATH * 2;
    if (!QueryFullProcessImageNameW(process, 0, image, &length)) {
        refuse(server, nullptr, L"the client's image name could not be read");
        return false;
    }
    BY_HANDLE_FILE_INFORMATION found = {};
    if (!identify(image, &found)) {
        refuse(server, image, L"the client's image could not be opened");
        return false;
    }
    if (found.dwVolumeSerialNumber == server->identity.dwVolumeSerialNumber &&
        found.nFileIndexHigh == server->identity.nFileIndexHigh && found.nFileIndexLow == server->identity.nFileIndexLow)
        return true;
    refuse(server, image, L"the client is another program");
    return false;
}

// finish closes the pipe at once, never waiting on the helper, so a hung or killed one holds no thread: what was written
// stays for the helper to read, and the close then ends its read with the pipe's end of data. FlushFileBuffers would wait
// as long as the helper does not read, and DisconnectNamedPipe would drop the unread reply and end the read with
// ERROR_PIPE_NOT_CONNECTED, which reads as a failure.
void finish(HANDLE pipe) { CloseHandle(pipe); }

DWORD WINAPI serve(void *parameter) {
    Connection *connection = static_cast<Connection *>(parameter);
    Server *server = connection->server;
    HANDLE pipe = connection->pipe;
    ULONG client = 0;
    HANDLE process = nullptr;
    if (GetNamedPipeClientProcessId(pipe, &client))
        process = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION | SYNCHRONIZE, FALSE, client);
    if (!process) refuse(server, nullptr, L"the client process could not be opened");
    if (!process || !isHelper(server, process)) {
        if (process) CloseHandle(process);
        finish(pipe);
        HeapFree(GetProcessHeap(), 0, connection);
        return 0;
    }
    char *request = static_cast<char *>(HeapAlloc(GetProcessHeap(), 0, requestLimit));
    DWORD length = 0;
    bool line = false;
    while (request && length < requestLimit && !line) {
        DWORD read = 0;
        if (!ReadFile(pipe, request + length, requestLimit - length, &read, nullptr) || read == 0) break;
        for (DWORD index = length; index < length + read; index++) line = line || request[index] == '\n';
        length += read;
    }
    if (!line) {
        if (request) HeapFree(GetProcessHeap(), 0, request);
        CloseHandle(process);
        finish(pipe);
        HeapFree(GetProcessHeap(), 0, connection);
        return 0;
    }
    connection->process = process;
    connection->replied = CreateEventW(nullptr, TRUE, FALSE, nullptr);
    // from here agterm owns the question and replies to it exactly once, the helper gone or not
    server->ask(server->context, connection, reinterpret_cast<const uint8_t *>(request), length, askerOf(client));
    SecureZeroMemory(request, length);
    HeapFree(GetProcessHeap(), 0, request);
    HANDLE waits[] = {connection->replied, process};
    if (WaitForMultipleObjects(2, waits, FALSE, INFINITE) == WAIT_OBJECT_0 + 1) {
        server->gone(server->context, connection);
        WaitForSingleObject(connection->replied, INFINITE);
    }
    finish(pipe);
    CloseHandle(process);
    CloseHandle(connection->replied);
    HeapFree(GetProcessHeap(), 0, connection);
    return 0;
}

DWORD WINAPI listenLoop(void *parameter) {
    Server *server = static_cast<Server *>(parameter);
    HANDLE pipe = server->first;
    for (;;) {
        if (pipe == INVALID_HANDLE_VALUE) {
            Sleep(1000);
            pipe = instance(server, false);
            continue;
        }
        BOOL connected = ConnectNamedPipe(pipe, nullptr) || GetLastError() == ERROR_PIPE_CONNECTED;
        if (connected) {
            Connection *connection = static_cast<Connection *>(HeapAlloc(GetProcessHeap(), HEAP_ZERO_MEMORY, sizeof(Connection)));
            // filled in before the thread starts, which may read them at once
            if (connection) {
                connection->server = server;
                connection->pipe = pipe;
            }
            HANDLE thread = connection ? CreateThread(nullptr, 0, serve, connection, 0, nullptr) : nullptr;
            if (thread) {
                CloseHandle(thread);
            } else {
                if (connection) HeapFree(GetProcessHeap(), 0, connection);
                finish(pipe);
            }
        } else {
            CloseHandle(pipe);
        }
        pipe = instance(server, false);
    }
}

bool userOnly(SECURITY_ATTRIBUTES *attributes) {
    HANDLE token = nullptr;
    if (!OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY, &token)) return false;
    BYTE buffer[256];
    DWORD size = 0;
    BOOL ok = GetTokenInformation(token, TokenUser, buffer, sizeof(buffer), &size);
    CloseHandle(token);
    if (!ok) return false;
    wchar_t *sid = nullptr;
    if (!ConvertSidToStringSidW(reinterpret_cast<TOKEN_USER *>(buffer)->User.Sid, &sid)) return false;
    wchar_t sddl[256];
    wsprintfW(sddl, L"D:P(A;;GA;;;%s)", sid);
    LocalFree(sid);
    PSECURITY_DESCRIPTOR descriptor = nullptr;
    if (!ConvertStringSecurityDescriptorToSecurityDescriptorW(sddl, SDDL_REVISION_1, &descriptor, nullptr)) return false;
    attributes->nLength = sizeof(*attributes);
    attributes->lpSecurityDescriptor = descriptor;
    attributes->bInheritHandle = FALSE;
    return true;
}

void reply(void *handle, uint8_t status, const void *sealed, uint32_t bytes, uint32_t capacity, const uint8_t *plain) {
    Connection *connection = static_cast<Connection *>(handle);
    if (InterlockedExchange(&connection->answered, 1)) return;
    DWORD written = 0;
    if (WriteFile(connection->pipe, &status, 1, &written, nullptr) && status == 'A') {
        if (sealed) nt_secret_write(connection->pipe, sealed, bytes, capacity);
        else if (plain && bytes) WriteFile(connection->pipe, plain, bytes, &written, nullptr);
    }
    SetEvent(connection->replied);
}
}  // namespace

extern "C" int32_t nt_askpass_start(const uint16_t *helper, nt_askpass_fn ask, nt_askpass_gone_fn gone,
                                    nt_askpass_refused_fn refused, void *context, uint16_t *name, uint32_t capacity) {
    Server *server = static_cast<Server *>(HeapAlloc(GetProcessHeap(), HEAP_ZERO_MEMORY, sizeof(Server)));
    if (!server) return 0;
    unsigned char random[16];
    if (lstrlenW(reinterpret_cast<const wchar_t *>(helper)) >= MAX_PATH ||
        !BCRYPT_SUCCESS(BCryptGenRandom(nullptr, random, sizeof(random), BCRYPT_USE_SYSTEM_PREFERRED_RNG)) ||
        !identify(reinterpret_cast<const wchar_t *>(helper), &server->identity) || !userOnly(&server->attributes)) {
        HeapFree(GetProcessHeap(), 0, server);
        return 0;
    }
    lstrcpyW(server->helper, reinterpret_cast<const wchar_t *>(helper));
    int at = wsprintfW(server->name, L"\\\\.\\pipe\\agterm-askpass-%lu-", GetCurrentProcessId());
    for (int index = 0; index < 16; index++) at += wsprintfW(server->name + at, L"%02x", random[index]);
    SecureZeroMemory(random, sizeof(random));
    server->ask = ask;
    server->gone = gone;
    server->refused = refused;
    server->context = context;
    server->first = instance(server, true);
    if (server->first == INVALID_HANDLE_VALUE || uint32_t(at) + 1 > capacity) {
        if (server->first != INVALID_HANDLE_VALUE) CloseHandle(server->first);
        LocalFree(server->attributes.lpSecurityDescriptor);
        HeapFree(GetProcessHeap(), 0, server);
        return 0;
    }
    lstrcpyW(reinterpret_cast<wchar_t *>(name), server->name);
    HANDLE thread = CreateThread(nullptr, 0, listenLoop, server, 0, nullptr);
    if (!thread) return 0;
    CloseHandle(thread);
    return 1;
}

extern "C" void nt_askpass_answer(void *connection, const void *sealed, uint32_t bytes, uint32_t capacity) {
    reply(connection, sealed ? 'A' : 'R', sealed, bytes, capacity, nullptr);
}

extern "C" void nt_askpass_answer_text(void *connection, const uint8_t *text, uint32_t length) {
    reply(connection, 'A', nullptr, length, 0, text);
}

extern "C" int32_t nt_package_family(uint16_t *name, uint32_t capacity) {
    UINT32 length = capacity;
    return GetCurrentPackageFamilyName(&length, reinterpret_cast<wchar_t *>(name)) == ERROR_SUCCESS ? 1 : 0;
}

extern "C" void nt_askpass_refuse(void *connection) { reply(connection, 'R', nullptr, 0, 0, nullptr); }
