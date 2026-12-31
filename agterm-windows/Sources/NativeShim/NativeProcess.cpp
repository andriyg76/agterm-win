#include "NativeShim.h"

#define NOMINMAX
#include <windows.h>
#include <tlhelp32.h>
#include <restartmanager.h>
#include <winternl.h>

#include <stdlib.h>
#include <string.h>


extern "C" void nt_process_snapshot(nt_process_fn each, void *context) {
    HANDLE snapshot = CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0);
    if (snapshot == INVALID_HANDLE_VALUE) return;
    PROCESSENTRY32W entry = {};
    entry.dwSize = sizeof(entry);
    for (BOOL more = Process32FirstW(snapshot, &entry); more; more = Process32NextW(snapshot, &entry)) {
        each(context, entry.th32ProcessID, entry.th32ParentProcessID, reinterpret_cast<const uint16_t *>(entry.szExeFile));
    }
    CloseHandle(snapshot);
}

extern "C" int32_t nt_process_command_line(uint32_t pid, uint16_t *out, int32_t capacity) {
    HANDLE process = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, pid);
    if (!process) return -1;
    // ProcessCommandLineInformation (Windows 8.1 and later) answers a UNICODE_STRING followed by its text
    const auto commandLineInformation = static_cast<PROCESSINFOCLASS>(60);
    ULONG size = 0;
    NtQueryInformationProcess(process, commandLineInformation, nullptr, 0, &size);
    int32_t length = -1;
    if (size >= sizeof(UNICODE_STRING)) {
        if (auto buffer = static_cast<UNICODE_STRING *>(malloc(size))) {
            if (NtQueryInformationProcess(process, commandLineInformation, buffer, size, &size) >= 0 && buffer->Buffer) {
                length = buffer->Length / sizeof(WCHAR);
                if (length <= capacity) memcpy(out, buffer->Buffer, length * sizeof(WCHAR));
            }
            free(buffer);
        }
    }
    CloseHandle(process);
    return length;
}

// nt_file_holders asks the Restart Manager which processes have `path` open, and copies up to `capacity` of their ids into
// `pids`. It returns how many there are, or -1 when Windows would not say.
extern "C" int32_t nt_file_holders(const uint16_t *path, uint32_t *pids, int32_t capacity) {
    DWORD session = 0;
    WCHAR key[CCH_RM_SESSION_KEY + 1] = {};
    if (RmStartSession(&session, 0, key) != ERROR_SUCCESS) return -1;
    int32_t count = -1;
    LPCWSTR files[] = {reinterpret_cast<LPCWSTR>(path)};
    if (RmRegisterResources(session, 1, files, 0, nullptr, 0, nullptr) == ERROR_SUCCESS) {
        UINT needed = 0, have = 0;
        DWORD reasons = 0;
        DWORD result = RmGetList(session, &needed, &have, nullptr, &reasons);
        if (result == ERROR_SUCCESS) {
            count = 0;
        } else if (result == ERROR_MORE_DATA) {
            // No STL here: the runners' MSVC headers refuse the Swift toolchain's clang (STL1000).
            RM_PROCESS_INFO *info = static_cast<RM_PROCESS_INFO *>(calloc(needed, sizeof(RM_PROCESS_INFO)));
            have = needed;
            if (info && RmGetList(session, &needed, &have, info, &reasons) == ERROR_SUCCESS) {
                count = static_cast<int32_t>(have);
                for (UINT i = 0; i < have && static_cast<int32_t>(i) < capacity; i++) pids[i] = info[i].Process.dwProcessId;
            }
            free(info);
        }
    }
    RmEndSession(session);
    return count;
}
