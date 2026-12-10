#pragma once

namespace nt {
// text is the app's translation of `key`, set through nt_set_text at launch, or `fallback` until then.
const wchar_t *text(const char *key, const wchar_t *fallback);
} // namespace nt
