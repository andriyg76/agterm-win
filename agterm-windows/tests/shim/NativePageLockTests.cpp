// g++ -std=c++17 -I agterm-windows/Sources/NativeShim agterm-windows/tests/shim/NativePageLockTests.cpp -o /tmp/t && /tmp/t
#include "NativePageLock.h"
#include <stdio.h>

static int failures = 0;
static void check(bool ok, const char *what) {
  if (!ok) { printf("FAIL %s\n", what); ++failures; }
}

int main() {
  const wchar_t *host = L"review.agterm";
  check(pagelock::request(L"https://review.agterm/shell.html", host), "the served shell loads");
  check(pagelock::request(L"HTTPS://Review.Agterm/review.js", host), "the served origin is matched without case");
  check(pagelock::request(L"data:image/png;base64,AAAA", host), "a carried picture loads");
  check(!pagelock::request(L"https://review.agterm.evil.invalid/x", host), "a longer host is another host");
  check(!pagelock::request(L"https://review.agterm:8443/x", host), "a port is another origin");
  check(!pagelock::request(L"https://user@review.agterm/x", host), "user info is another origin");
  check(!pagelock::request(L"http://review.agterm/x", host), "plain http is refused");
  check(!pagelock::request(L"https://h1.invalid/i.png", host), "a remote picture is refused");
  check(!pagelock::request(L"https://review.agterm", host), "the origin without a path is refused");
  check(!pagelock::request(L"https://h1.invalid/x", L""), "no served host serves nothing");
  check(!pagelock::navigation(L"javascript:alert(1)", host), "a javascript: navigation is refused");
  check(!pagelock::navigation(L"about:blank", host), "about:blank is not the page");
  check(!pagelock::navigation(L"data:text/html,x", host), "data: is no document of the page");
  int srcdocs = 0;
  check(pagelock::frame(L"about:srcdoc", &srcdocs), "the rendered page's frame loads once");
  check(!pagelock::frame(L"about:srcdoc", &srcdocs), "a second srcdoc frame is refused");
  int fresh = 0;
  check(!pagelock::frame(L"https://review.agterm/shell.html", &fresh), "a frame never loads an address, even the shell");
  check(!pagelock::frame(L"about:blank", &fresh), "a frame never loads about:blank");
  check(!pagelock::message(L"about:srcdoc", host), "the rendered frame cannot message the app");
  check(!pagelock::message(nullptr, host), "a message with no source is dropped");
  check(pagelock::message(L"https://review.agterm/shell.html", host), "the shell messages the app");
  if (failures == 0) printf("PASS page lock\n");
  return failures == 0 ? 0 : 1;
}
