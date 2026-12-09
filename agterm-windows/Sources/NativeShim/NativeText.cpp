#include "NativeShim.h"
#include "NativeText.h"

#include <string>
#include <unordered_map>

namespace {
// written at launch before any window opens and only read after, so the pointers text hands out stay valid
std::unordered_map<std::string, std::wstring> &table() {
    static std::unordered_map<std::string, std::wstring> strings;
    return strings;
}
} // namespace

void nt_set_text(const char *key, const uint16_t *text) {
    if (key && text) table()[key] = reinterpret_cast<const wchar_t *>(text);
}

const wchar_t *nt::text(const char *key, const wchar_t *fallback) {
    auto found = table().find(key);
    return found == table().end() ? fallback : found->second.c_str();
}
