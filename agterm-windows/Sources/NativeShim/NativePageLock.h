#pragma once
// What a locked page (nt_page_lock) may load, open and send: only its served origin, data: inside it, and one srcdoc frame.
// Plain C on wchar_t with no Windows header, so tests/shim/NativePageLockTests.cpp runs it on Linux too.
#include <wchar.h>

namespace pagelock {

inline wchar_t lower(wchar_t c) { return (c >= L'A' && c <= L'Z') ? static_cast<wchar_t>(c + 32) : c; }

inline bool startsWith(const wchar_t *text, const wchar_t *prefix) {
  if (!text || !prefix) return false;
  for (; *prefix; ++text, ++prefix) {
    if (!*text || lower(*text) != lower(*prefix)) return false;
  }
  return true;
}

// served is https://HOST/..., the address the app answers itself; a port, user info or another host is not it
inline bool served(const wchar_t *uri, const wchar_t *host) {
  if (!host || !*host || !startsWith(uri, L"https://")) return false;
  const wchar_t *rest = uri + 8;
  if (!startsWith(rest, host)) return false;
  return rest[wcslen(host)] == L'/';
}

// request is any load the page makes: a picture the review carries comes as data:, everything else from the app
inline bool request(const wchar_t *uri, const wchar_t *host) { return served(uri, host) || startsWith(uri, L"data:"); }

// navigation is the page's own document; a link, a refresh or a script never takes the page anywhere else
inline bool navigation(const wchar_t *uri, const wchar_t *host) { return served(uri, host); }

// frame lets one about:srcdoc frame load per document, the rendered page; a second one or any address is refused
inline bool frame(const wchar_t *uri, int *srcdocs) {
  if (!uri || !srcdocs || wcscmp(uri, L"about:srcdoc") != 0 || *srcdocs > 0) return false;
  ++*srcdocs;
  return true;
}

// message comes from the page's own document only, never from a frame or another origin that got loaded
inline bool message(const wchar_t *source, const wchar_t *host) { return served(source, host); }

} // namespace pagelock
