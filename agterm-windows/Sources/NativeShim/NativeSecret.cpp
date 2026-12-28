// An answer typed for ssh (#588): read out of a masked edit control into a block CryptProtectMemory seals for this process
// only, so it never sits in plain memory nor in a Swift string; unsealed only into a scratch block while it is written to
// the askpass helper's pipe, and every copy is wiped. No STL: this code is linked into a Swift build whose C++ library
// differs from the one GitHub's runners carry.
#include "NativeShim.h"

#define NOMINMAX
#include <windows.h>
#include <dpapi.h>

namespace {
constexpr DWORD block = CRYPTPROTECTMEMORY_BLOCK_SIZE;

DWORD rounded(DWORD bytes) { return (bytes / block + 1) * block; }

void *allocate(DWORD bytes) { return HeapAlloc(GetProcessHeap(), HEAP_ZERO_MEMORY, bytes); }

void release(void *memory, DWORD bytes) {
    if (!memory) return;
    SecureZeroMemory(memory, bytes);
    HeapFree(GetProcessHeap(), 0, memory);
}
}  // namespace

extern "C" void *nt_secret_take(void *edit, uint32_t *bytes, uint32_t *capacity) {
    *bytes = 0;
    *capacity = 0;
    HWND control = static_cast<HWND>(edit);
    int length = GetWindowTextLengthW(control);
    if (length <= 0) return nullptr;
    DWORD wideBytes = DWORD(length + 1) * sizeof(wchar_t);
    wchar_t *wide = static_cast<wchar_t *>(allocate(wideBytes));
    if (!wide) return nullptr;
    int read = GetWindowTextW(control, wide, length + 1);
    // the control's own text goes first: overwritten in place, then emptied
    wchar_t *mask = static_cast<wchar_t *>(allocate(wideBytes));
    if (mask) {
        for (int index = 0; index < length; index++) mask[index] = L'x';
        SetWindowTextW(control, mask);
        release(mask, wideBytes);
    }
    SetWindowTextW(control, L"");
    int utf8 = read > 0 ? WideCharToMultiByte(CP_UTF8, 0, wide, read, nullptr, 0, nullptr, nullptr) : 0;
    if (utf8 <= 0) {
        release(wide, wideBytes);
        return nullptr;
    }
    DWORD size = rounded(DWORD(utf8));
    char *sealed = static_cast<char *>(allocate(size));
    if (!sealed) {
        release(wide, wideBytes);
        return nullptr;
    }
    WideCharToMultiByte(CP_UTF8, 0, wide, read, sealed, utf8, nullptr, nullptr);
    release(wide, wideBytes);
    if (!CryptProtectMemory(sealed, size, CRYPTPROTECTMEMORY_SAME_PROCESS)) {
        release(sealed, size);
        return nullptr;
    }
    *bytes = uint32_t(utf8);
    *capacity = size;
    return sealed;
}

extern "C" int32_t nt_secret_write(void *pipe, const void *sealed, uint32_t bytes, uint32_t capacity) {
    if (!sealed || capacity == 0 || bytes > capacity) return 0;
    char *scratch = static_cast<char *>(allocate(capacity));
    if (!scratch) return 0;
    CopyMemory(scratch, sealed, capacity);
    BOOL ok = CryptUnprotectMemory(scratch, capacity, CRYPTPROTECTMEMORY_SAME_PROCESS);
    DWORD written = 0;
    if (ok) ok = WriteFile(static_cast<HANDLE>(pipe), scratch, bytes, &written, nullptr) && written == bytes;
    release(scratch, capacity);
    return ok ? 1 : 0;
}

extern "C" void nt_secret_free(void *sealed, uint32_t capacity) { release(sealed, capacity); }
