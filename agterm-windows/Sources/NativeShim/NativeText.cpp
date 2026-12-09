#include "NativeShim.h"
#include "NativeText.h"

#include <stdlib.h>
#include <string.h>
#include <wchar.h>

namespace {
// written at launch before any window opens and only read after, so the pointers text hands out stay valid;
// plain C storage, as MSVC's STL headers refuse the Swift toolchain's clang
struct Entry {
    char *key;
    wchar_t *text;
};
Entry *entries = nullptr;
size_t count = 0, capacity = 0;
} // namespace

void nt_set_text(const char *key, const uint16_t *text) {
    if (!key || !text) return;
    const wchar_t *wide = reinterpret_cast<const wchar_t *>(text);
    for (size_t index = 0; index < count; index++) {
        if (strcmp(entries[index].key, key) != 0) continue;
        free(entries[index].text);
        entries[index].text = _wcsdup(wide);
        return;
    }
    if (count == capacity) {
        size_t next = capacity ? capacity * 2 : 64;
        auto grown = static_cast<Entry *>(realloc(entries, next * sizeof(Entry)));
        if (!grown) return;
        entries = grown;
        capacity = next;
    }
    entries[count++] = Entry{_strdup(key), _wcsdup(wide)};
}

const wchar_t *nt::text(const char *key, const wchar_t *fallback) {
    for (size_t index = 0; index < count; index++) {
        if (strcmp(entries[index].key, key) == 0) return entries[index].text ? entries[index].text : fallback;
    }
    return fallback;
}
