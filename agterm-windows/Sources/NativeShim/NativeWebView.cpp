#include "NativeShim.h"

#include "../../vendor/webview2/include/WebView2.h"
#include <wrl.h>

#include "NativeBuffer.h"
#include "NativePageCard.h"
#include "NativePageLock.h"

#include <shlwapi.h>
#include <windowsx.h>
#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <wchar.h>

using Microsoft::WRL::Callback;
using Microsoft::WRL::ComPtr;

namespace {

constexpr UINT kPageSetup = WM_APP + 40;
// a browser that starts and never answers would leave its page loading for good, so its start has a limit (nt_page_start_limit)
constexpr UINT_PTR kStartTimer = 1, kLateStartTimer = 2;
constexpr UINT kBrowserGone = WM_APP + 41;
UINT g_startLimit = 30000;
UINT g_lateStart = 0;
// with a release file, a held start waits for that file instead of g_lateStart, checking it every kLateReleasePoll ms
wchar_t g_lateRelease[MAX_PATH * 2] = {};
constexpr UINT kLateReleasePoll = 200;
unsigned g_nextSerial = 0;
constexpr int kMaxPages = 32;
// PageNewWindow.token in AgtermWinKit: beyond every nt_page_execute token, so no page message can pose as one
constexpr int64_t kNewWindowToken = INT64_MAX;
// a Ctrl-Tab press agterm takes from the page for the session switcher; the text is "true" with Shift held
constexpr int64_t kCtrlTabToken = INT64_MAX - 1;

struct PageMessage {
  PageMessage *next = nullptr;
  int64_t token = 0;
  wchar_t *json = nullptr;
};

// a request for the page's own origin, held until the app answers it with nt_page_respond
struct PageResource {
  PageResource *next = nullptr;
  int64_t id = 0;
  ComPtr<ICoreWebView2WebResourceRequestedEventArgs> args;
  ComPtr<ICoreWebView2Deferral> deferral;
};

const wchar_t *const kFocusFind = L"window.agtermTextFocusSearch && window.agtermTextFocusSearch()";

struct PageView {
  HWND parent = nullptr;
  HWND host = nullptr;
  ComPtr<ICoreWebView2Controller> controller;
  ComPtr<ICoreWebView2> web;
  int32_t state = 0; // 0 loading, 1 loaded, 2 failed
  // serial tells this page's browser callbacks from those of an earlier page that had the same host window
  unsigned serial = 0;
  // starting while a browser start runs; startFailed once one failed or ran past its limit, which a navigation or a reload retries
  bool starting = false, startFailed = false, lateDone = false;
  // attempt numbers each start; only the latest one's failure fails the page, while any one's controller is taken
  unsigned attempt = 0, lateAttempt = 0;
  ULONGLONG startedAt = 0, startTook = 0;
  // the failure card (nt_page_failure_card) covers a failed page that shows no document; WebView2's own error page after a
  // failed navigation is such a document, so the card stays away from it
  wchar_t *cardTitle = nullptr, *cardDetail = nullptr, *cardButton = nullptr;
  uint32_t cardForeground = 0, cardBackground = 0xFFFFFF;
  bool cardShown = false, cardFocus = false, webErrorPage = false;
  // the last top-level navigation that started: an earlier one's completion is superseded and no longer counts
  UINT64 lastNavigation = 0;
  // the last navigation started over a loaded document and has not replaced it yet: an abort then leaves that
  // document shown
  bool overDocument = false;
  RECT cardButtonRect{};
  int64_t cardGeneration = 0;
  bool findPending = false; // Ctrl+F came while loading: Find takes the keys once the document has drawn it
  wchar_t error[256]{};
  wchar_t title[512]{};
  bool canGoBack = false, canGoForward = false;
  wchar_t pendingPath[MAX_PATH]{};
  wchar_t pendingUrl[2048]{};
  wchar_t *pendingHtml = nullptr;
  wchar_t dataFolder[MAX_PATH]{};
  bool persistent = false;
  // an isolated page runs InPrivate on a profile of its own (`p<pid>-<profile>`) in the shared browser (takeProfile)
  bool isolated = false;
  unsigned profile = 0;
  ComPtr<ICoreWebView2Environment> env;
  bool pendingFile = false;
  wchar_t *scripts = nullptr;
  wchar_t *startScript = nullptr;
  wchar_t *startScriptId = nullptr;
  wchar_t *themeScript = nullptr;
  wchar_t *themeScriptId = nullptr;
  uint32_t themeBackground = 0xFFFFFFFF;
  bool pageScripts = true;
  bool blockNetwork = false;
  // servedScriptsOff answers served documents with a policy that runs none of their own scripts, while agterm's injected
  // ones (the bridge, data-agterm buttons, Esc) still run, which turning scripts off would stop too
  bool servedScriptsOff = false;
  // a locked page (nt_page_lock) loads and opens only its served origin and one srcdoc frame, and only its own document
  // may send the app a message; srcdocs counts that frame's loads for the current document
  bool locked = false;
  int srcdocs = 0;
  PageMessage *messages = nullptr;
  wchar_t servedHost[128]{};
  PageResource *resources = nullptr;
  int64_t nextResource = 0;
  bool closed = false;
  bool wantsFocus = false;
  // a failed page's keys are the app's (nt_page_keys_off): the host keeps the focus and the document gets none
  bool keysOff = false;
  bool webFocused = false;
  // the last Ctrl or Alt key the browser saw pressed (nt_page_took_key): a page's chord message counts only for it
  UINT pressedKey = 0;
  // lendsCtrlTab gives a --ctrl-tab page Ctrl-Tab first (upstream #1520); its script reports a press it left unused
  bool lendsCtrlTab = false;
  int32_t pressedMods = 0;
  ULONGLONG pressedAt = 0;
  // the zoom the app set (nt_page_zoom); a change WebView2 reports away from it is the user's Ctrl+wheel or Ctrl+plus/minus
  double zoom = 1;
};

constexpr UINT kPageRefocus = WM_APP + 0x52;

// a page that keeps no login runs InPrivate, so its cookies and storage end with its browser; InPrivate pages of one
// profile share them, so a page that must not see another's (NT_PAGE_ISOLATED) gets a profile of its own. A persistent
// page takes the saved default profile that nt_browser_clear empties
HRESULT createController(PageView *view, ICoreWebView2Environment *env, ICoreWebView2CreateCoreWebView2ControllerCompletedHandler *done) {
  if (view->persistent) return env->CreateCoreWebView2Controller(view->host, done);
  // a runtime that cannot open a page InPrivate refuses it rather than open it on the saved profile
  ComPtr<ICoreWebView2Environment10> env10;
  ComPtr<ICoreWebView2ControllerOptions> options;
  HRESULT hr = env->QueryInterface(IID_PPV_ARGS(&env10));
  if (SUCCEEDED(hr)) hr = env10->CreateCoreWebView2ControllerOptions(&options);
  if (SUCCEEDED(hr)) hr = options->put_IsInPrivateModeEnabled(TRUE);
  wchar_t name[32];
  if (SUCCEEDED(hr) && view->isolated) {
    bool named = _snwprintf_s(name, 32, _TRUNCATE, L"p%lu-%u", GetCurrentProcessId(), view->profile) >= 0;
    hr = named ? options->put_ProfileName(name) : E_FAIL;
  }
  if (FAILED(hr)) return hr;
  return env10->CreateCoreWebView2ControllerWithOptions(view->host, options.Get(), done);
}

void changed(PageView *view) { PostMessageW(GetAncestor(view->host, GA_ROOT), NT_PAGE_STATE, 0, 0); }

// readLocation copies what the web view shows now: its title and where its history can go (nt_page_source reads the
// address live)
void readLocation(PageView *view) {
  if (!view->web) return;
  PWSTR text = nullptr;
  if (SUCCEEDED(view->web->get_DocumentTitle(&text)) && text) {
    wcsncpy_s(view->title, text, _TRUNCATE);
    CoTaskMemFree(text);
  }
  BOOL back = FALSE, forward = FALSE;
  view->web->get_CanGoBack(&back);
  view->web->get_CanGoForward(&forward);
  view->canGoBack = back != FALSE;
  view->canGoForward = forward != FALSE;
}

// WideText grows a wide string; the shim stays off the C++ library, whose MSVC headers refuse the toolchain's clang
struct WideText {
  wchar_t *text = nullptr;
  size_t length = 0, capacity = 0;
  ~WideText() { free(text); }
  void add(const wchar_t *more, size_t count) {
    if (length + count + 1 > capacity) {
      size_t grown = (length + count + 1) * 2;
      auto *bigger = static_cast<wchar_t *>(realloc(text, grown * sizeof(wchar_t)));
      if (!bigger) return;
      text = bigger;
      capacity = grown;
    }
    memcpy(text + length, more, count * sizeof(wchar_t));
    length += count;
    text[length] = 0;
  }
  void add(const wchar_t *more) { add(more, wcslen(more)); }
};

void addJSONString(WideText &out, const wchar_t *text) {
  out.add(L"\"");
  for (const wchar_t *c = text; *c; c++) {
    if (*c == L'"' || *c == L'\\') {
      out.add(L"\\");
      out.add(c, 1);
    } else if (*c < 0x20) {
      wchar_t escaped[8];
      swprintf(escaped, 8, L"\\u%04x", static_cast<unsigned>(*c));
      out.add(escaped);
    } else {
      out.add(c, 1);
    }
  }
  out.add(L"\"");
}

// filePaths appends to `out` a JSON array of the paths of the files a page posted with postMessageWithAdditionalObjects
// (an accepting page's drop); false when it posted none
bool filePaths(ICoreWebView2WebMessageReceivedEventArgs *args, WideText &out) {
  ComPtr<ICoreWebView2WebMessageReceivedEventArgs2> withObjects;
  ComPtr<ICoreWebView2ObjectCollectionView> objects;
  UINT32 count = 0;
  if (FAILED(args->QueryInterface(IID_PPV_ARGS(&withObjects))) || FAILED(withObjects->get_AdditionalObjects(&objects)) || !objects ||
      FAILED(objects->get_Count(&count)) || count == 0) {
    return false;
  }
  out.add(L"[");
  bool first = true;
  for (UINT32 index = 0; index < count; index++) {
    ComPtr<IUnknown> object;
    ComPtr<ICoreWebView2File> file;
    PWSTR path = nullptr;
    if (FAILED(objects->GetValueAtIndex(index, &object)) || !object || FAILED(object.As(&file)) || FAILED(file->get_Path(&path)) || !path) continue;
    if (!first) out.add(L",");
    first = false;
    addJSONString(out, path);
    CoTaskMemFree(path);
  }
  out.add(L"]");
  return true;
}

void enqueue(PageView *view, int64_t token, const wchar_t *json) {
  auto *message = new PageMessage();
  message->token = token;
  message->json = _wcsdup(json ? json : L"null");
  PageMessage **tail = &view->messages;
  while (*tail) tail = &(*tail)->next;
  *tail = message;
  changed(view);
}

// holdServed defers a request for the page's own origin and hands its address to the app as a message with a negative
// token; false for any other request
bool holdServed(PageView *view, ICoreWebView2WebResourceRequestedEventArgs *args) {
  ComPtr<ICoreWebView2WebResourceRequest> request;
  LPWSTR uri = nullptr;
  if (FAILED(args->get_Request(&request)) || FAILED(request->get_Uri(&uri)) || !uri) return false;
  wchar_t prefix[160];
  swprintf_s(prefix, L"https://%s/", view->servedHost);
  bool ours = _wcsnicmp(uri, prefix, wcslen(prefix)) == 0;
  ComPtr<ICoreWebView2Deferral> deferral;
  if (ours && SUCCEEDED(args->GetDeferral(&deferral))) {
    auto *resource = new PageResource();
    resource->id = ++view->nextResource;
    resource->args = args;
    resource->deferral = deferral;
    resource->next = view->resources;
    view->resources = resource;
    enqueue(view, -resource->id, uri);
  }
  CoTaskMemFree(uri);
  return ours;
}

void applySettings(PageView *view) {
  if (!view->web) return;
  ComPtr<ICoreWebView2Settings> settings;
  if (SUCCEEDED(view->web->get_Settings(&settings))) settings->put_IsScriptEnabled(view->pageScripts ? TRUE : FALSE);
}

void fail(PageView *view, const wchar_t *what, HRESULT result) {
  view->state = 2;
  swprintf_s(view->error, L"%ls (0x%08lX)", what, static_cast<unsigned long>(result));
  changed(view);
}

void failStart(PageView *view, const wchar_t *what, HRESULT result) {
  KillTimer(view->host, kStartTimer);
  view->starting = false;
  view->startFailed = true;
  fail(view, what, result);
}

// comReady initializes COM for the page's UI thread, which WebView2 needs as an STA and nothing else in the app sets up.
// A failure is a start failure, so the card's Reload tries again.
bool comReady(PageView *view) {
  HRESULT com = CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);
  if (FAILED(com) && com != RPC_E_CHANGED_MODE) {
    failStart(view, L"COM initialization failed", com);
    return false;
  }
  return true;
}

PageView *g_pages[kMaxPages]{};
HWND g_pageHosts[kMaxPages]{};

PageView *pageOf(HWND host) {
  for (int i = 0; i < kMaxPages; ++i) {
    if (g_pageHosts[i] == host) return g_pages[i];
  }
  return nullptr;
}

// livePage is the page a browser callback was started for, null once it is gone: a start can answer after the page closed
PageView *livePage(HWND host, unsigned serial) {
  PageView *view = pageOf(host);
  return view && view->serial == serial ? view : nullptr;
}

// replaces one document-start script slot; a later navigation runs the new script before the page's own scripts
void replaceStartScript(PageView *view, const wchar_t *script, wchar_t *PageView::*slot) {
  if (!view->web) return;
  if (view->*slot) {
    view->web->RemoveScriptToExecuteOnDocumentCreated(view->*slot);
    free(view->*slot);
    view->*slot = nullptr;
  }
  if (!script) return;
  HWND host = view->host;
  view->web->AddScriptToExecuteOnDocumentCreated(
      script, Callback<ICoreWebView2AddScriptToExecuteOnDocumentCreatedCompletedHandler>([host, slot](HRESULT result, LPCWSTR id) -> HRESULT {
                PageView *live = pageOf(host);
                if (live && SUCCEEDED(result) && id) {
                  free(live->*slot);
                  live->*slot = _wcsdup(id);
                }
                return S_OK;
              }).Get());
}

void applyStartScript(PageView *view) { replaceStartScript(view, view->startScript, &PageView::startScriptId); }

// the theme style at document start, and for a themed page a transparent web view over the host painting the theme
// background, as a Mac's drawsBackground off and underPageBackgroundColor: an opaque canvas would have Chromium paint
// its own dark canvas under `color-scheme: dark`. 0xFFFFFFFF keeps WebView2's white canvas.
void applyTheme(PageView *view) {
  replaceStartScript(view, view->themeScript, &PageView::themeScriptId);
  InvalidateRect(view->host, nullptr, TRUE);
  ComPtr<ICoreWebView2Controller2> controller2;
  if (!view->controller || FAILED(view->controller.As(&controller2))) return;
  COREWEBVIEW2_COLOR canvas = view->themeBackground == 0xFFFFFFFF ? COREWEBVIEW2_COLOR{255, 255, 255, 255} : COREWEBVIEW2_COLOR{0, 0, 0, 0};
  controller2->put_DefaultBackgroundColor(canvas);
}

bool reservePage(HWND host, PageView *view) {
  for (int i = 0; i < kMaxPages; ++i) {
    if (g_pageHosts[i] == nullptr) {
      g_pageHosts[i] = host;
      g_pages[i] = view;
      return true;
    }
  }
  return false;
}

void releasePage(HWND host) {
  for (int i = 0; i < kMaxPages; ++i) {
    if (g_pageHosts[i] == host) {
      g_pageHosts[i] = nullptr;
      g_pages[i] = nullptr;
      return;
    }
  }
}

void fileUri(wchar_t *out, size_t outChars, const wchar_t *path) {
  if (outChars < 9) return;
  wcscpy_s(out, outChars, L"file:///");
  size_t used = wcslen(out);
  if (used + 1 >= outChars) return;
  wcscpy_s(out + used, outChars - used, path);
  for (wchar_t *c = out; *c; ++c) {
    if (*c == L'\\') *c = L'/';
  }
}

void removeTree(const wchar_t *folder) {
  wchar_t from[MAX_PATH + 2]{};
  wcsncpy_s(from, MAX_PATH, folder, _TRUNCATE); // double-null terminated
  SHFILEOPSTRUCTW op{};
  op.wFunc = FO_DELETE;
  op.pFrom = from;
  op.fFlags = FOF_NO_UI;
  SHFileOperationW(&op);
}

// An isolated page's profile `p<pid>-<n>` is InPrivate, so nothing of it outlives its browser in memory, but WebView2
// still makes a folder for it, EBWebView\WV2Profile_p<pid>-<n>. A name is never given twice: an InPrivate profile of the
// same name in a live browser can still hold the data of a page that closed, and the process id keeps another agterm on
// the same folder from taking it. A browser's exit removes the folders of its pages' profiles (watchProfile); the first
// isolated page of a run removes those of processes no longer running, and the `pages` folders of builds before this.
unsigned profileNext = 0;
struct ProfileBrowser {
  UINT32 pid = 0;
  ComPtr<ICoreWebView2Environment5> env;
  EventRegistrationToken token{};
  shim::Buffer<unsigned> numbers;
};
shim::Buffer<ProfileBrowser *> profileBrowsers;

bool running(DWORD pid) {
  HANDLE process = pid ? OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, pid) : nullptr;
  DWORD code = 0;
  bool alive = process && GetExitCodeProcess(process, &code) && code == STILL_ACTIVE;
  if (process) CloseHandle(process);
  return alive;
}

void sweepProfiles(const wchar_t *base) {
  wchar_t pattern[MAX_PATH], folder[MAX_PATH];
  if (_snwprintf_s(folder, MAX_PATH, _TRUNCATE, L"%ls\\pages", base) >= 0) removeTree(folder);
  if (_snwprintf_s(pattern, MAX_PATH, _TRUNCATE, L"%ls\\EBWebView\\WV2Profile_p*", base) < 0) return;
  WIN32_FIND_DATAW found{};
  HANDLE find = FindFirstFileW(pattern, &found);
  if (find == INVALID_HANDLE_VALUE) return;
  do {
    if (!(found.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY)) continue;
    DWORD pid = wcstoul(found.cFileName + wcslen(L"WV2Profile_p"), nullptr, 10);
    if (running(pid)) continue;
    if (_snwprintf_s(folder, MAX_PATH, _TRUNCATE, L"%ls\\EBWebView\\%ls", base, found.cFileName) >= 0) removeTree(folder);
  } while (FindNextFileW(find, &found));
  FindClose(find);
}

// takeProfile gives an isolated page its number; the run's first also sweeps what earlier runs left
unsigned takeProfile(const wchar_t *base) {
  if (profileNext == 0) sweepProfiles(base);
  return ++profileNext;
}

// watchProfile records the browser a page's profile lives in, once its controller exists, so that browser's exit
// removes the profile's folder
void watchProfile(PageView *view) {
  UINT32 pid = 0;
  if (!view->web || FAILED(view->web->get_BrowserProcessId(&pid)) || !pid) return;
  ProfileBrowser *browser = nullptr;
  for (auto *known : profileBrowsers) {
    if (known->pid == pid) browser = known;
  }
  if (!browser) {
    ComPtr<ICoreWebView2Environment5> env5;
    if (!view->env || FAILED(view->env.As(&env5))) return;
    browser = new ProfileBrowser();
    browser->pid = pid;
    browser->env = env5;
    wchar_t *base = _wcsdup(view->dataFolder);
    HRESULT added = env5->add_BrowserProcessExited(
        Callback<ICoreWebView2BrowserProcessExitedEventHandler>([browser, base](ICoreWebView2Environment *, IUnknown *) -> HRESULT {
          for (unsigned n : browser->numbers) {
            wchar_t folder[MAX_PATH];
            if (_snwprintf_s(folder, MAX_PATH, _TRUNCATE, L"%ls\\EBWebView\\WV2Profile_p%lu-%u", base, GetCurrentProcessId(), n) >= 0) {
              removeTree(folder);
            }
          }
          browser->env->remove_BrowserProcessExited(browser->token);
          for (size_t i = 0; i < profileBrowsers.size(); ++i) {
            if (profileBrowsers[i] != browser) continue;
            profileBrowsers.remove(i);
            break;
          }
          delete browser;
          free(base);
          return S_OK;
        }).Get(),
        &browser->token);
    if (FAILED(added)) {
      free(base);
      delete browser;
      return;
    }
    profileBrowsers.push(browser);
  }
  browser->numbers.push(view->profile);
}

// focusFind hands a text page's Find the keys now, or once the page loading has finished
static void focusFind(PageView *view) {
  if (view->web && view->state == 1) view->web->ExecuteScript(kFocusFind, nullptr);
  else view->findPending = true;
}

// startBrowser creates the page's browser, failing the page if it has not answered within the start limit; a late answer
// still brings the page up, and only the first controller to arrive is kept
void createEnvironment(PageView *view, unsigned attempt);

void startBrowser(PageView *view) {
  view->starting = true;
  view->startedAt = GetTickCount64();
  unsigned attempt = ++view->attempt;
  SetTimer(view->host, kStartTimer, g_startLimit, nullptr);
  if (g_lateStart && !view->lateDone) {
    view->lateDone = true;
    view->lateAttempt = attempt;
    SetTimer(view->host, kLateStartTimer, !g_lateRelease[0] ? g_lateStart : kLateReleasePoll, nullptr);
    return;
  }
  createEnvironment(view, attempt);
}

void createEnvironment(PageView *view, unsigned attempt) {
  HWND host = view->host;
  unsigned serial = view->serial;
  auto envHandler = Callback<ICoreWebView2CreateCoreWebView2EnvironmentCompletedHandler>(
      [host, serial, attempt](HRESULT result, ICoreWebView2Environment *env) -> HRESULT {
        PageView *view = livePage(host, serial);
        if (!view || view->controller) return S_OK;
        if (FAILED(result) || !env) {
          if (attempt == view->attempt) failStart(view, L"WebView2 environment failed", result);
          return S_OK;
        }
        view->env = env;
        HRESULT created = createController(
            view, env,
            Callback<ICoreWebView2CreateCoreWebView2ControllerCompletedHandler>(
                [host, serial, attempt, env = ComPtr<ICoreWebView2Environment>(env)](HRESULT result, ICoreWebView2Controller *controller) -> HRESULT {
                  PageView *view = livePage(host, serial);
                  if (!view || view->controller) {
                    if (controller) controller->Close();
                    return S_OK;
                  }
                  if (FAILED(result) || !controller) {
                    if (attempt == view->attempt) failStart(view, L"WebView2 controller failed", result);
                    return S_OK;
                  }
                  KillTimer(view->host, kStartTimer);
                  view->starting = false;
                  view->startTook = GetTickCount64() - view->startedAt;
                  if (view->state == 2) {
                    // the start had run past its limit: the page comes up after all
                    view->state = 0;
                    view->error[0] = 0;
                    view->startFailed = false;
                    changed(view);
                  }
                  view->controller = controller;
                  ComPtr<ICoreWebView2> web;
                  controller->get_CoreWebView2(&web);
                  view->web = web;
                  if (view->isolated) watchProfile(view);
                  controller->put_IsVisible(TRUE);
                  RECT bounds{0, 0, 0, 0};
                  GetClientRect(view->host, &bounds);
                  if (bounds.right < 1) bounds.right = 1;
                  if (bounds.bottom < 1) bounds.bottom = 1;
                  controller->put_Bounds(bounds);
                  applySettings(view);
                  applyStartScript(view);
                  applyTheme(view);
                  // with page scripts off (a PDF page) PageEscapeKeys cannot run, so a bare Esc or Ctrl+. is read here;
                  // WebView2 counts Esc as an accelerator always and Ctrl+. as one since Ctrl is held
                  EventRegistrationToken keyToken{};
                  controller->add_AcceleratorKeyPressed(
                      Callback<ICoreWebView2AcceleratorKeyPressedEventHandler>(
                          [view](ICoreWebView2Controller *, ICoreWebView2AcceleratorKeyPressedEventArgs *args) -> HRESULT {
                            // the browser's reload keys reload through agterm, so a page reloads from its source as the
                            // strip's Reload does (upstream #1306's reload_page), not the document WebView2 last loaded
                            {
                              COREWEBVIEW2_KEY_EVENT_KIND kind{};
                              UINT key = 0;
                              COREWEBVIEW2_PHYSICAL_KEY_STATUS status{};
                              args->get_KeyEventKind(&kind);
                              args->get_VirtualKey(&key);
                              args->get_PhysicalKeyStatus(&status);
                              bool ctrl = GetKeyState(VK_CONTROL) < 0, alt = GetKeyState(VK_MENU) < 0, shift = GetKeyState(VK_SHIFT) < 0;
                              if ((kind == COREWEBVIEW2_KEY_EVENT_KIND_KEY_DOWN || kind == COREWEBVIEW2_KEY_EVENT_KIND_SYSTEM_KEY_DOWN) &&
                                  !status.WasKeyDown && (ctrl || alt)) {
                                view->pressedKey = key;
                                view->pressedMods = (ctrl ? 1 : 0) | (alt ? 2 : 0) | (shift ? 4 : 0);
                                view->pressedAt = GetTickCount64();
                              }
                              // Ctrl-Tab is the session switcher's, held repeats included, unless the page borrows it
                              if (key == VK_TAB && ctrl && !alt) {
                                if (view->lendsCtrlTab && view->pageScripts && !view->keysOff) return S_OK;
                                args->put_Handled(TRUE);
                                if (kind == COREWEBVIEW2_KEY_EVENT_KIND_KEY_DOWN || kind == COREWEBVIEW2_KEY_EVENT_KIND_SYSTEM_KEY_DOWN) {
                                  enqueue(view, kCtrlTabToken, shift ? L"true" : L"false");
                                }
                                return S_OK;
                              }
                              bool reload = !alt && !shift && ((key == VK_F5 && !ctrl) || (key == 'R' && ctrl));
                              // and Ctrl+F is agterm's Find, never WebView2's own find bar
                              bool find = ctrl && !alt && !shift && key == 'F';
                              // WebView2's own Ctrl+0 goes back to the factor the app last set, not to actual size
                              if (ctrl && !alt && !shift && (key == '0' || key == VK_NUMPAD0) &&
                                  (kind == COREWEBVIEW2_KEY_EVENT_KIND_KEY_DOWN || kind == COREWEBVIEW2_KEY_EVENT_KIND_KEY_UP)) {
                                args->put_Handled(TRUE);
                                if (kind == COREWEBVIEW2_KEY_EVENT_KIND_KEY_DOWN && !status.WasKeyDown) {
                                  enqueue(view, 0, L"{\"agtermPageZoom\":1.0000}");
                                }
                                return S_OK;
                              }
                              if ((reload || find) && (kind == COREWEBVIEW2_KEY_EVENT_KIND_KEY_DOWN || kind == COREWEBVIEW2_KEY_EVENT_KIND_KEY_UP)) {
                                bool first = kind == COREWEBVIEW2_KEY_EVENT_KIND_KEY_DOWN && !status.WasKeyDown;
                                // the browser holds the next keys until Handled is set, so a script sent first focuses a text
                                // page's Find before them; through the host it came after a fast typist's first letters
                                if (first && find) focusFind(view);
                                args->put_Handled(TRUE);
                                if (first) {
                                  enqueue(view, 0, find ? L"{\"agtermPageFind\":true}" : L"{\"agtermPageReload\":true}");
                                }
                                return S_OK;
                              }
                            }
                            if (view->pageScripts && !view->keysOff) return S_OK;
                            // a failed page whose document still has the focus hands it to the host on its next key
                            if (view->keysOff) {
                              args->put_Handled(TRUE);
                              PostMessageW(view->host, kPageRefocus, 0, 0);
                            }
                            COREWEBVIEW2_KEY_EVENT_KIND kind{};
                            UINT key = 0;
                            COREWEBVIEW2_PHYSICAL_KEY_STATUS status{};
                            if (FAILED(args->get_KeyEventKind(&kind)) || kind != COREWEBVIEW2_KEY_EVENT_KIND_KEY_DOWN) return S_OK;
                            args->get_VirtualKey(&key);
                            args->get_PhysicalKeyStatus(&status);
                            bool ctrl = GetKeyState(VK_CONTROL) < 0, alt = GetKeyState(VK_MENU) < 0, shift = GetKeyState(VK_SHIFT) < 0;
                            bool escape = key == VK_ESCAPE && !ctrl && !alt && !shift;
                            bool period = key == VK_OEM_PERIOD && ctrl && !alt && !shift;
                            if (!(escape || period)) return S_OK;
                            args->put_Handled(TRUE);
                            if (!status.WasKeyDown) enqueue(view, 0, L"{\"agtermPageEscape\":true}");
                            return S_OK;
                          })
                          .Get(),
                      &keyToken);
                  controller->put_ZoomFactor(view->zoom);
                  EventRegistrationToken zoomToken{};
                  controller->add_ZoomFactorChanged(
                      Callback<ICoreWebView2ZoomFactorChangedEventHandler>([view](ICoreWebView2Controller *sender, IUnknown *) -> HRESULT {
                        double factor = 1;
                        if (FAILED(sender->get_ZoomFactor(&factor)) || fabs(factor - view->zoom) < 0.001) return S_OK;
                        wchar_t json[64];
                        swprintf_s(json, L"{\"agtermPageZoom\":%.4f}", factor);
                        enqueue(view, 0, json);
                        return S_OK;
                      }).Get(),
                      &zoomToken);
                  EventRegistrationToken gotFocusToken{}, lostFocusToken{};
                  controller->add_GotFocus(Callback<ICoreWebView2FocusChangedEventHandler>(
                                               [view](ICoreWebView2Controller *, IUnknown *) -> HRESULT {
                                                 view->webFocused = true;
                                                 // a click on a failed page gives its document the focus back
                                                 if (view->keysOff) PostMessageW(view->host, kPageRefocus, 0, 0);
                                                 return S_OK;
                                               })
                                               .Get(),
                                           &gotFocusToken);
                  controller->add_LostFocus(Callback<ICoreWebView2FocusChangedEventHandler>(
                                                [view](ICoreWebView2Controller *, IUnknown *) -> HRESULT {
                                                  view->webFocused = false;
                                                  return S_OK;
                                                })
                                                .Get(),
                                            &lostFocusToken);
                  // a page whose browser or renderer ended shows nothing live, and fails as a Mac page whose web
                  // content process terminated does
                  EventRegistrationToken processToken{};
                  web->add_ProcessFailed(
                      Callback<ICoreWebView2ProcessFailedEventHandler>(
                          [view](ICoreWebView2 *, ICoreWebView2ProcessFailedEventArgs *args) -> HRESULT {
                            COREWEBVIEW2_PROCESS_FAILED_KIND kind{};
                            if (FAILED(args->get_ProcessFailedKind(&kind))) return S_OK;
                            if (kind != COREWEBVIEW2_PROCESS_FAILED_KIND_BROWSER_PROCESS_EXITED &&
                                kind != COREWEBVIEW2_PROCESS_FAILED_KIND_RENDER_PROCESS_EXITED) {
                              return S_OK;
                            }
                            view->state = 2;
                            view->webErrorPage = false;
                            wcscpy_s(view->error, kind == COREWEBVIEW2_PROCESS_FAILED_KIND_BROWSER_PROCESS_EXITED
                                                      ? L"the page's browser process ended"
                                                      : L"the page's renderer process ended");
                            // a browser that ended cannot reload, so the page lets it go and its Reload starts another
                            if (kind == COREWEBVIEW2_PROCESS_FAILED_KIND_BROWSER_PROCESS_EXITED) PostMessageW(view->host, kBrowserGone, 0, 0);
                            changed(view);
                            return S_OK;
                          })
                          .Get(),
                      &processToken);
                  EventRegistrationToken messageToken{};
                  web->add_WebMessageReceived(
                      Callback<ICoreWebView2WebMessageReceivedEventHandler>(
                          [view](ICoreWebView2 *, ICoreWebView2WebMessageReceivedEventArgs *args) -> HRESULT {
                            if (view->locked) {
                              LPWSTR source = nullptr;
                              bool own = SUCCEEDED(args->get_Source(&source)) && pagelock::message(source, view->servedHost);
                              CoTaskMemFree(source);
                              if (!own) return S_OK;
                            }
                            PWSTR json = nullptr;
                            if (SUCCEEDED(args->get_WebMessageAsJson(&json)) && json) {
                              WideText wrapped;
                              wrapped.add(L"{\"agtermPaths\":");
                              if (filePaths(args, wrapped)) {
                                wrapped.add(L",\"message\":");
                                wrapped.add(json);
                                wrapped.add(L"}");
                                enqueue(view, 0, wrapped.text);
                              } else {
                                enqueue(view, 0, json);
                              }
                              CoTaskMemFree(json);
                            }
                            return S_OK;
                          })
                          .Get(),
                      &messageToken);
                  // no WebView2 popup window, ever: the app decides the address as a Mac does (#600)
                  EventRegistrationToken windowToken{};
                  web->add_NewWindowRequested(
                      Callback<ICoreWebView2NewWindowRequestedEventHandler>(
                          [view](ICoreWebView2 *, ICoreWebView2NewWindowRequestedEventArgs *args) -> HRESULT {
                            args->put_Handled(TRUE);
                            // a locked page opens a link through its own message, which the app checks
                            if (view->locked) return S_OK;
                            LPWSTR uri = nullptr;
                            BOOL user = FALSE;
                            args->get_IsUserInitiated(&user);
                            if (FAILED(args->get_Uri(&uri)) || !uri) return S_OK;
                            WideText request;
                            request.add(L"{\"url\":");
                            addJSONString(request, uri);
                            request.add(user ? L",\"user\":true}" : L",\"user\":false}");
                            enqueue(view, kNewWindowToken, request.text);
                            CoTaskMemFree(uri);
                            return S_OK;
                          })
                          .Get(),
                      &windowToken);
                  ComPtr<ICoreWebView2_2> web2;
                  if (SUCCEEDED(web.As(&web2))) {
                    EventRegistrationToken loadedToken{};
                    web2->add_DOMContentLoaded(
                        Callback<ICoreWebView2DOMContentLoadedEventHandler>(
                            [view](ICoreWebView2 *, ICoreWebView2DOMContentLoadedEventArgs *) -> HRESULT {
                              // a page with scripts off may skip the document-start copy; the theme script is idempotent
                              if (view->themeScript && view->web) view->web->ExecuteScript(view->themeScript, nullptr);
                              if (view->scripts && view->web) view->web->ExecuteScript(view->scripts, nullptr);
                              return S_OK;
                            })
                            .Get(),
                        &loadedToken);
                  }
                  web->AddWebResourceRequestedFilter(L"*", COREWEBVIEW2_WEB_RESOURCE_CONTEXT_ALL);
                  EventRegistrationToken requestToken{};
                  ComPtr<ICoreWebView2Environment> requestEnv = env;
                  web->add_WebResourceRequested(
                      Callback<ICoreWebView2WebResourceRequestedEventHandler>(
                          [view, requestEnv](ICoreWebView2 *, ICoreWebView2WebResourceRequestedEventArgs *args) -> HRESULT {
                            if (view->servedHost[0] && holdServed(view, args)) return S_OK;
                            if (view->locked) {
                              ComPtr<ICoreWebView2WebResourceRequest> request;
                              LPWSTR uri = nullptr;
                              bool allowed = SUCCEEDED(args->get_Request(&request)) && SUCCEEDED(request->get_Uri(&uri)) &&
                                             pagelock::request(uri, view->servedHost);
                              CoTaskMemFree(uri);
                              if (allowed) return S_OK;
                              ComPtr<ICoreWebView2WebResourceResponse> refusal;
                              requestEnv->CreateWebResourceResponse(nullptr, 403, L"Blocked", L"", &refusal);
                              args->put_Response(refusal.Get());
                              return S_OK;
                            }
                            if (!view->blockNetwork) return S_OK;
                            COREWEBVIEW2_WEB_RESOURCE_CONTEXT context = COREWEBVIEW2_WEB_RESOURCE_CONTEXT_ALL;
                            args->get_ResourceContext(&context);
                            if (context == COREWEBVIEW2_WEB_RESOURCE_CONTEXT_DOCUMENT) return S_OK;
                            ComPtr<ICoreWebView2WebResourceResponse> refusal;
                            requestEnv->CreateWebResourceResponse(nullptr, 403, L"Blocked", L"", &refusal);
                            args->put_Response(refusal.Get());
                            return S_OK;
                          })
                          .Get(),
                      &requestToken);
                  EventRegistrationToken lockNavToken{}, lockFrameToken{};
                  web->add_NavigationStarting(
                      Callback<ICoreWebView2NavigationStartingEventHandler>(
                          [view](ICoreWebView2 *, ICoreWebView2NavigationStartingEventArgs *args) -> HRESULT {
                            UINT64 id = 0;
                            if (SUCCEEDED(args->get_NavigationId(&id))) view->lastNavigation = id;
                            view->overDocument = view->state == 1;
                            if (!view->locked) return S_OK;
                            LPWSTR uri = nullptr;
                            bool allowed = SUCCEEDED(args->get_Uri(&uri)) && pagelock::navigation(uri, view->servedHost);
                            CoTaskMemFree(uri);
                            if (allowed) {
                              view->srcdocs = 0;
                            } else {
                              args->put_Cancel(TRUE);
                            }
                            return S_OK;
                          })
                          .Get(),
                      &lockNavToken);
                  web->add_FrameNavigationStarting(
                      Callback<ICoreWebView2NavigationStartingEventHandler>(
                          [view](ICoreWebView2 *, ICoreWebView2NavigationStartingEventArgs *args) -> HRESULT {
                            if (!view->locked) return S_OK;
                            LPWSTR uri = nullptr;
                            if (!SUCCEEDED(args->get_Uri(&uri)) || !pagelock::frame(uri, &view->srcdocs)) args->put_Cancel(TRUE);
                            CoTaskMemFree(uri);
                            return S_OK;
                          })
                          .Get(),
                      &lockFrameToken);
                  ComPtr<ICoreWebView2_4> web4;
                  if (SUCCEEDED(web.As(&web4))) {
                    EventRegistrationToken downloadToken{};
                    web4->add_DownloadStarting(
                        Callback<ICoreWebView2DownloadStartingEventHandler>(
                            [view](ICoreWebView2 *, ICoreWebView2DownloadStartingEventArgs *args) -> HRESULT {
                              if (view->locked) args->put_Cancel(TRUE);
                              return S_OK;
                            })
                            .Get(),
                        &downloadToken);
                  }
                  EventRegistrationToken navToken{};
                  web->add_NavigationCompleted(
                      Callback<ICoreWebView2NavigationCompletedEventHandler>(
                          [view](ICoreWebView2 *, ICoreWebView2NavigationCompletedEventArgs *args) -> HRESULT {
                            BOOL success = FALSE;
                            args->get_IsSuccess(&success);
                            UINT64 id = 0;
                            // a load that a later one replaced, or that ended late after a failed reload, has no say
                            // (upstream f23f18a31)
                            if (SUCCEEDED(args->get_NavigationId(&id)) && id != view->lastNavigation) return S_OK;
                            COREWEBVIEW2_WEB_ERROR_STATUS status = COREWEBVIEW2_WEB_ERROR_STATUS_UNKNOWN;
                            if (!success) args->get_WebErrorStatus(&status);
                            // a file page's own window.stop() ends its navigation as aborted, an http page's or
                            // the lock's as canceled: either is a stop only while the earlier document is still
                            // shown, and a first load that never drew one fails
                            bool stopped = view->overDocument && (status == COREWEBVIEW2_WEB_ERROR_STATUS_OPERATION_CANCELED ||
                                                                  status == COREWEBVIEW2_WEB_ERROR_STATUS_CONNECTION_ABORTED);
                            if (!success && stopped) {
                              // a cancel nothing follows is the page's own window.stop() or a navigation the lock
                              // refused: the shown document stays, loaded
                              view->state = 1;
                              view->error[0] = 0;
                              view->findPending = false;
                              changed(view);
                              return S_OK;
                            }
                            view->webErrorPage = !success;
                            if (success) {
                              view->state = 1;
                              view->error[0] = 0;
                              readLocation(view);
                              if (view->findPending && view->web) view->web->ExecuteScript(kFocusFind, nullptr);
                            } else {
                              view->state = 2;
                              swprintf_s(view->error, L"navigation failed (web error %d)", static_cast<int>(status));
                            }
                            view->findPending = false;
                            changed(view);
                            return S_OK;
                          })
                          .Get(),
                      &navToken);
                  // the navigation's own document began to replace the shown one: an abort from here on is a failure
                  EventRegistrationToken contentToken{};
                  web->add_ContentLoading(Callback<ICoreWebView2ContentLoadingEventHandler>(
                                              [view](ICoreWebView2 *, ICoreWebView2ContentLoadingEventArgs *args) -> HRESULT {
                                                UINT64 id = 0;
                                                if (SUCCEEDED(args->get_NavigationId(&id)) && id == view->lastNavigation) {
                                                  view->overDocument = false;
                                                }
                                                return S_OK;
                                              })
                                              .Get(),
                                          &contentToken);
                  // a history step, a fragment change or a title the page sets later reach the model too
                  EventRegistrationToken historyToken{}, titleToken{};
                  web->add_HistoryChanged(Callback<ICoreWebView2HistoryChangedEventHandler>(
                                              [view](ICoreWebView2 *, IUnknown *) -> HRESULT {
                                                readLocation(view);
                                                changed(view);
                                                return S_OK;
                                              })
                                              .Get(),
                                          &historyToken);
                  web->add_DocumentTitleChanged(Callback<ICoreWebView2DocumentTitleChangedEventHandler>(
                                                    [view](ICoreWebView2 *, IUnknown *) -> HRESULT {
                                                      readLocation(view);
                                                      changed(view);
                                                      return S_OK;
                                                    })
                                                    .Get(),
                                                &titleToken);
                  if (view->pendingFile && view->pendingPath[0]) {
                    wchar_t uri[MAX_PATH + 16];
                    fileUri(uri, sizeof(uri) / sizeof(uri[0]), view->pendingPath);
                    view->web->Navigate(uri);
                  } else if (view->pendingUrl[0]) {
                    view->web->Navigate(view->pendingUrl);
                  } else if (view->pendingHtml) {
                    view->web->NavigateToString(view->pendingHtml);
                  }
                  free(view->pendingHtml);
                  view->pendingHtml = nullptr;
                  if (view->wantsFocus && !view->keysOff && GetFocus() == view->host) {
                    controller->MoveFocus(COREWEBVIEW2_MOVE_FOCUS_REASON_PROGRAMMATIC);
                  }
                  return S_OK;
                })
                .Get());
        if (FAILED(created) && attempt == view->attempt) failStart(view, L"WebView2 controller failed", created);
        return S_OK;
      });
  // a failure returned here never reaches the handler
  HRESULT started = CreateCoreWebView2EnvironmentWithOptions(nullptr, view->dataFolder[0] ? view->dataFolder : nullptr,
                                                             nullptr, envHandler.Get());
  if (FAILED(started) && attempt == view->attempt) failStart(view, L"WebView2 environment failed", started);
}

// retryStart starts the browser again for a page whose start failed, when it is told to show something
void retryStart(PageView *view) {
  if (view->controller || view->starting || !view->startFailed) return;
  view->state = 0;
  view->error[0] = 0;
  if (comReady(view)) startBrowser(view);
  changed(view);
}

shim::PageCard cardOf(PageView *view) {
  return shim::PageCard{view->cardTitle, view->cardDetail, view->cardButton, view->cardForeground, view->cardBackground,
                        view->cardFocus && GetFocus() == view->host};
}

void publishCard(PageView *view) {
  view->cardButtonRect = shim::pageCardMeasure(view->host, cardOf(view)).button;
  view->cardGeneration = shim::pageCardPublish(view->host, cardOf(view), view->cardButtonRect);
}

// showCard puts the card up or takes it down as the page's failure and its document say
void showCard(PageView *view) {
  bool shown = view->cardTitle && !(view->web && view->webErrorPage);
  if (shown == view->cardShown) {
    if (shown) {
      InvalidateRect(view->host, nullptr, TRUE);
      publishCard(view);
    }
    return;
  }
  view->cardShown = shown;
  if (view->controller) view->controller->put_IsVisible(shown ? FALSE : TRUE);
  InvalidateRect(view->host, nullptr, TRUE);
  if (shown) {
    publishCard(view);
    shim::pageCardAnnounce(view->host, cardOf(view));
  } else {
    view->cardFocus = false;
    nt_panel_access_drop(view->host);
  }
}

void cardReload(PageView *view) { enqueue(view, 0, L"{\"agtermPageFailureReload\":true}"); }

LRESULT CALLBACK pageHostProc(HWND hwnd, UINT msg, WPARAM wParam, LPARAM lParam) {
  if (msg == kPageSetup) {
    PageView *view = pageOf(hwnd);
    if (!view) return DefWindowProcW(hwnd, msg, wParam, lParam);
    if (comReady(view)) startBrowser(view);
    return 0;
  }
  if (msg == kBrowserGone) {
    PageView *view = pageOf(hwnd);
    if (!view || !view->controller) return 0;
    view->controller->Close();
    view->controller.Reset();
    view->web.Reset();
    view->env.Reset();
    free(view->startScriptId);
    free(view->themeScriptId);
    view->startScriptId = view->themeScriptId = nullptr;
    view->startFailed = true;
    if (view->cardShown) InvalidateRect(hwnd, nullptr, TRUE);
    return 0;
  }
  if (msg == WM_TIMER && wParam == kLateStartTimer && g_lateRelease[0] &&
      GetFileAttributesW(g_lateRelease) == INVALID_FILE_ATTRIBUTES) {
    return 0;
  }
  if (msg == WM_TIMER && (wParam == kStartTimer || wParam == kLateStartTimer)) {
    KillTimer(hwnd, wParam);
    PageView *view = pageOf(hwnd);
    if (!view) return 0;
    if (wParam == kLateStartTimer) { if (!view->controller) createEnvironment(view, view->lateAttempt); }
    else if (view->starting && !view->controller) failStart(view, L"the browser did not start", HRESULT_FROM_WIN32(ERROR_TIMEOUT));
    return 0;
  }
  if (msg == WM_PAINT) {
    PageView *view = pageOf(hwnd);
    if (!view || !view->cardShown) return DefWindowProcW(hwnd, msg, wParam, lParam);
    PAINTSTRUCT paint{};
    HDC dc = BeginPaint(hwnd, &paint);
    RECT client{};
    GetClientRect(hwnd, &client);
    view->cardButtonRect = shim::pageCardPaint(dc, client, static_cast<int>(GetDpiForWindow(hwnd)), cardOf(view)).button;
    EndPaint(hwnd, &paint);
    return 0;
  }
  if (msg == WM_SIZE) {
    PageView *view = pageOf(hwnd);
    if (view && view->cardShown) showCard(view);
  }
  if (msg == WM_LBUTTONUP) {
    PageView *view = pageOf(hwnd);
    POINT at{GET_X_LPARAM(lParam), GET_Y_LPARAM(lParam)};
    if (view && view->cardShown && PtInRect(&view->cardButtonRect, at)) cardReload(view);
    return 0;
  }
  if (msg == WM_GETOBJECT) {
    PageView *view = pageOf(hwnd);
    if (view && view->cardShown) {
      if (LRESULT answer = nt_panel_access_object(hwnd, wParam, lParam)) return answer;
    }
    return DefWindowProcW(hwnd, msg, wParam, lParam);
  }
  if (msg == NT_PANEL_ACT) {
    PageView *view = pageOf(hwnd);
    if (view && view->cardShown && wParam == 2 && static_cast<int64_t>(lParam) == view->cardGeneration)
      cardReload(view);
    return 0;
  }
  if (msg == WM_KILLFOCUS || msg == WM_SETFOCUS) {
    PageView *view = pageOf(hwnd);
    if (view && view->cardShown && view->cardFocus) InvalidateRect(hwnd, &view->cardButtonRect, TRUE);
    if (msg == WM_KILLFOCUS) return DefWindowProcW(hwnd, msg, wParam, lParam);
  }
  if (msg == WM_ERASEBKGND) {
    PageView *view = pageOf(hwnd);
    if (!view || view->themeBackground == 0xFFFFFFFF) return DefWindowProcW(hwnd, msg, wParam, lParam);
    uint32_t color = view->themeBackground;
    HBRUSH brush = CreateSolidBrush(RGB(color >> 16 & 0xFF, color >> 8 & 0xFF, color & 0xFF));
    RECT client{};
    GetClientRect(hwnd, &client);
    FillRect(reinterpret_cast<HDC>(wParam), &client, brush);
    DeleteObject(brush);
    return 1;
  }
  if (msg == WM_SETFOCUS) {
    // the document takes keys only through MoveFocus; a focus that comes before the controller waits for it
    PageView *view = pageOf(hwnd);
    if (view && view->keysOff) view->wantsFocus = false;
    else if (view && view->controller) view->controller->MoveFocus(COREWEBVIEW2_MOVE_FOCUS_REASON_PROGRAMMATIC);
    else if (view) view->wantsFocus = true;
    return 0;
  }
  if (msg == kPageRefocus) {
    PageView *view = pageOf(hwnd);
    if (view && view->keysOff) SetFocus(hwnd);
    return 0;
  }
  // with the keys off the host holds the focus: the app's loop has already taken its chords, a bare Esc or Ctrl+.
  // closes as PageEscapeKeys does, and every other key goes nowhere; Alt chords keep their system meaning
  if (msg == WM_KEYDOWN || msg == WM_KEYUP || msg == WM_CHAR || msg == WM_DEADCHAR) {
    PageView *view = pageOf(hwnd);
    if (!view || !view->keysOff) return DefWindowProcW(hwnd, msg, wParam, lParam);
    bool repeat = (lParam & (1 << 30)) != 0;
    bool ctrl = GetKeyState(VK_CONTROL) < 0, alt = GetKeyState(VK_MENU) < 0, shift = GetKeyState(VK_SHIFT) < 0;
    bool escape = wParam == VK_ESCAPE && !ctrl && !alt && !shift;
    bool period = wParam == VK_OEM_PERIOD && ctrl && !alt && !shift;
    // Tab puts the keys on the card's one button and takes them off it again; Enter or Space there reloads
    if (view->cardShown && msg == WM_KEYDOWN && !ctrl && !alt) {
      if (wParam == VK_TAB) {
        view->cardFocus = !view->cardFocus;
        InvalidateRect(hwnd, nullptr, TRUE);
        publishCard(view);
        return 0;
      }
      if ((wParam == VK_RETURN || wParam == VK_SPACE) && view->cardFocus && !repeat) {
        cardReload(view);
        return 0;
      }
    }
    if (msg == WM_KEYDOWN && !repeat && (escape || period)) enqueue(view, 0, L"{\"agtermPageEscape\":true}");
    return 0;
  }
  return DefWindowProcW(hwnd, msg, wParam, lParam);
}

void ensureHostClass() {
  static bool registered = false;
  if (registered) return;
  WNDCLASSEXW wc{};
  wc.cbSize = sizeof(wc);
  wc.lpfnWndProc = pageHostProc;
  wc.hInstance = GetModuleHandleW(nullptr);
  wc.lpszClassName = L"agterm-page";
  wc.hCursor = LoadCursorW(nullptr, MAKEINTRESOURCEW(32512));
  RegisterClassExW(&wc);
  registered = true;
}

} // namespace

extern "C" void *nt_page_create(void *parent, const uint16_t *dataFolder, int32_t mode) {
  ensureHostClass();
  HWND parentHwnd = static_cast<HWND>(parent);
  HWND host = CreateWindowExW(WS_EX_NOPARENTNOTIFY, L"agterm-page", nullptr,
                              WS_CHILD | WS_VISIBLE | WS_CLIPSIBLINGS, 0, 0, 1, 1, parentHwnd, nullptr,
                              GetModuleHandleW(nullptr), nullptr);
  if (!host) return nullptr;
  auto *view = new PageView();
  view->serial = ++g_nextSerial;
  view->parent = parentHwnd;
  view->host = host;
  view->persistent = mode == NT_PAGE_SAVED;
  bool unplaced = false;
  if (mode == NT_PAGE_ISOLATED && !dataFolder) {
    // a profile of its own needs the folder its browser keeps them in
    unplaced = true;
  } else if (dataFolder) {
    wcscpy_s(view->dataFolder, reinterpret_cast<const wchar_t *>(dataFolder));
    if (mode == NT_PAGE_ISOLATED) {
      view->isolated = true;
      view->profile = takeProfile(view->dataFolder);
    }
  }
  if (!reservePage(host, view)) {
    delete view;
    DestroyWindow(host);
    return nullptr;
  }
  if (unplaced) fail(view, L"no folder of its own for the page", E_INVALIDARG);
  else PostMessageW(host, kPageSetup, 0, 0);
  return host;
}

extern "C" void nt_page_destroy(void *page) {
  HWND host = static_cast<HWND>(page);
  PageView *view = pageOf(host);
  if (view) {
    if (view->controller) view->controller->Close();
    view->controller.Reset();
    view->web.Reset();
    view->env.Reset();
    free(view->pendingHtml);
    free(view->scripts);
    free(view->startScript);
    free(view->startScriptId);
    free(view->themeScript);
    free(view->themeScriptId);
    free(view->cardTitle);
    free(view->cardDetail);
    free(view->cardButton);
    nt_panel_access_drop(host);
    while (view->messages) {
      PageMessage *message = view->messages;
      view->messages = message->next;
      free(message->json);
      delete message;
    }
    while (view->resources) {
      PageResource *resource = view->resources;
      view->resources = resource->next;
      resource->deferral->Complete();
      delete resource;
    }
    delete view;
    releasePage(host);
  }
  DestroyWindow(host);
}

extern "C" void nt_page_move(void *page, int32_t x, int32_t y, int32_t width, int32_t height) {
  HWND host = static_cast<HWND>(page);
  SetWindowPos(host, nullptr, x, y, width, height, SWP_NOZORDER | SWP_NOACTIVATE);
  PageView *view = pageOf(host);
  if (view && view->controller) {
    RECT bounds{0, 0, width, height};
    view->controller->put_Bounds(bounds);
  }
}

extern "C" void nt_page_focus(void *page) { SetFocus(static_cast<HWND>(page)); }

extern "C" void nt_page_keys_off(void *page, int32_t off) {
  HWND host = static_cast<HWND>(page);
  PageView *view = pageOf(host);
  if (!view || view->keysOff == (off != 0)) return;
  view->keysOff = off != 0;
  HWND focused = GetFocus();
  bool holds = view->webFocused || focused == host || (focused && IsChild(host, focused));
  if (!holds) return;
  if (view->keysOff) SetFocus(host);
  else if (view->controller) view->controller->MoveFocus(COREWEBVIEW2_MOVE_FOCUS_REASON_PROGRAMMATIC);
}

extern "C" void nt_page_zoom(void *page, double factor) {
  PageView *view = pageOf(static_cast<HWND>(page));
  if (!view) return;
  view->zoom = factor;
  if (view->controller) view->controller->put_ZoomFactor(factor);
}

extern "C" void nt_page_lend_ctrl_tab(void *page, int32_t lend) {
  PageView *view = pageOf(static_cast<HWND>(page));
  if (view) view->lendsCtrlTab = lend != 0;
}

extern "C" int32_t nt_page_took_key(void *page, int32_t key, int32_t mods) {
  PageView *view = pageOf(static_cast<HWND>(page));
  if (!view) return 0;
  bool took = view->pressedKey != 0 && view->pressedKey == static_cast<UINT>(key) && view->pressedMods == mods &&
              GetTickCount64() - view->pressedAt < 1500;
  view->pressedKey = 0;
  return took ? 1 : 0;
}

extern "C" int32_t nt_page_web_focused(void *page) {
  PageView *view = pageOf(static_cast<HWND>(page));
  return view && view->webFocused && !view->keysOff ? 1 : 0;
}

extern "C" void nt_page_devtools(void *page, const uint16_t *method, const uint16_t *params, int64_t token) {
  PageView *view = pageOf(static_cast<HWND>(page));
  if (!view) return;
  if (!view->web || !method || !params) {
    enqueue(view, token, L"null");
    return;
  }
  HWND host = view->host;
  HRESULT started = view->web->CallDevToolsProtocolMethod(
      reinterpret_cast<const wchar_t *>(method), reinterpret_cast<const wchar_t *>(params),
      Callback<ICoreWebView2CallDevToolsProtocolMethodCompletedHandler>([host, token](HRESULT result, LPCWSTR json) -> HRESULT {
        if (PageView *live = pageOf(host)) enqueue(live, token, SUCCEEDED(result) && json && *json ? json : L"null");
        return S_OK;
      }).Get());
  if (FAILED(started)) enqueue(view, token, L"null");
}

extern "C" int32_t nt_page_keys_are_off(void *window) {
  PageView *view = pageOf(static_cast<HWND>(window));
  return view && view->keysOff ? 1 : 0;
}

extern "C" void nt_page_navigate_file(void *page, const uint16_t *path) {
  HWND host = static_cast<HWND>(page);
  PageView *view = pageOf(host);
  if (!view || !path) return;
  view->pendingFile = true;
  free(view->pendingHtml);
  view->pendingHtml = nullptr;
  wcscpy_s(view->pendingPath, reinterpret_cast<const wchar_t *>(path));
  view->pendingUrl[0] = 0;
  view->state = 0;
  if (view->web) {
    wchar_t uri[MAX_PATH + 16];
    fileUri(uri, sizeof(uri) / sizeof(uri[0]), view->pendingPath);
    view->web->Navigate(uri);
  } else {
    retryStart(view);
  }
}

extern "C" void nt_page_navigate_html(void *page, const uint16_t *html) {
  HWND host = static_cast<HWND>(page);
  PageView *view = pageOf(host);
  if (!view || !html) return;
  view->state = 0;
  if (view->web) {
    view->web->NavigateToString(reinterpret_cast<const wchar_t *>(html));
    return;
  }
  view->pendingFile = false;
  view->pendingUrl[0] = 0;
  free(view->pendingHtml);
  view->pendingHtml = _wcsdup(reinterpret_cast<const wchar_t *>(html));
  retryStart(view);
}

extern "C" void nt_page_navigate_url(void *page, const uint16_t *url) {
  HWND host = static_cast<HWND>(page);
  PageView *view = pageOf(host);
  if (!view || !url) return;
  view->pendingFile = false;
  free(view->pendingHtml);
  view->pendingHtml = nullptr;
  wcscpy_s(view->pendingUrl, reinterpret_cast<const wchar_t *>(url));
  view->state = 0;
  if (view->web) view->web->Navigate(view->pendingUrl);
  else retryStart(view);
}

extern "C" void nt_page_focus_find(void *page) {
  if (PageView *view = pageOf(static_cast<HWND>(page))) focusFind(view);
}

extern "C" int32_t nt_page_state(void *page) {
  PageView *view = pageOf(static_cast<HWND>(page));
  return view ? view->state : 2;
}

extern "C" int32_t nt_page_title(void *page, uint16_t *out, int32_t capacity) {
  PageView *view = pageOf(static_cast<HWND>(page));
  if (!view || capacity <= 0) return 0;
  const wchar_t *title = view->title;
  int32_t length = static_cast<int32_t>(wcslen(title));
  if (out && length < capacity) {
    memcpy(out, title, static_cast<size_t>(length + 1) * sizeof(wchar_t));
  }
  return length;
}

extern "C" int32_t nt_page_source(void *page, uint16_t *out, int32_t capacity) {
  PageView *view = pageOf(static_cast<HWND>(page));
  if (!view || !view->web || capacity <= 0) return 0;
  LPWSTR source = nullptr;
  if (FAILED(view->web->get_Source(&source)) || !source) return 0;
  int32_t length = static_cast<int32_t>(wcslen(source));
  if (out && length < capacity) memcpy(out, source, static_cast<size_t>(length + 1) * sizeof(wchar_t));
  CoTaskMemFree(source);
  return length;
}

extern "C" void nt_page_configure(void *page, const uint16_t *scripts, int32_t pageScripts, int32_t blockNetwork) {
  PageView *view = pageOf(static_cast<HWND>(page));
  if (!view) return;
  free(view->scripts);
  view->scripts = scripts ? _wcsdup(reinterpret_cast<const wchar_t *>(scripts)) : nullptr;
  view->pageScripts = pageScripts != 0;
  view->blockNetwork = blockNetwork != 0;
  applySettings(view);
}

extern "C" void nt_page_start_script(void *page, const uint16_t *script) {
  PageView *view = pageOf(static_cast<HWND>(page));
  if (!view) return;
  free(view->startScript);
  view->startScript = script ? _wcsdup(reinterpret_cast<const wchar_t *>(script)) : nullptr;
  applyStartScript(view);
}

extern "C" void nt_page_theme(void *page, const uint16_t *script, uint32_t background) {
  PageView *view = pageOf(static_cast<HWND>(page));
  if (!view) return;
  free(view->themeScript);
  view->themeScript = script ? _wcsdup(reinterpret_cast<const wchar_t *>(script)) : nullptr;
  view->themeBackground = background;
  applyTheme(view);
}

extern "C" void nt_page_execute(void *page, const uint16_t *script, int64_t token) {
  PageView *view = pageOf(static_cast<HWND>(page));
  if (!view) return;
  if (!view->web || !script) {
    enqueue(view, token, L"null");
    return;
  }
  HWND host = view->host;
  HRESULT started = view->web->ExecuteScript(
      reinterpret_cast<const wchar_t *>(script),
      Callback<ICoreWebView2ExecuteScriptCompletedHandler>([host, token](HRESULT result, LPCWSTR json) -> HRESULT {
        // the page may be destroyed before the result arrives
        if (PageView *live = pageOf(host)) enqueue(live, token, SUCCEEDED(result) ? json : L"null");
        return S_OK;
      }).Get());
  if (FAILED(started)) enqueue(view, token, L"null");
}

extern "C" int32_t nt_page_take_message(void *page, int64_t *token, uint16_t *out, int32_t capacity) {
  PageView *view = pageOf(static_cast<HWND>(page));
  if (!view || !view->messages) return -1;
  PageMessage *message = view->messages;
  int32_t length = static_cast<int32_t>(wcslen(message->json));
  if (token) *token = message->token;
  if (!out || length >= capacity) return length;
  memcpy(out, message->json, static_cast<size_t>(length + 1) * sizeof(wchar_t));
  view->messages = message->next;
  free(message->json);
  delete message;
  return length;
}

extern "C" int32_t nt_page_error(void *page, uint16_t *out, int32_t capacity) {
  PageView *view = pageOf(static_cast<HWND>(page));
  if (!view || capacity <= 0) return 0;
  int32_t length = static_cast<int32_t>(wcslen(view->error));
  if (out && length < capacity) {
    memcpy(out, view->error, static_cast<size_t>(length + 1) * sizeof(wchar_t));
  }
  return length;
}

extern "C" int32_t nt_page_go(void *page, int32_t delta) {
  PageView *view = pageOf(static_cast<HWND>(page));
  if (!view || !view->web) return 0;
  BOOL can = FALSE;
  if (delta < 0) {
    view->web->get_CanGoBack(&can);
    if (can) view->web->GoBack();
  } else {
    view->web->get_CanGoForward(&can);
    if (can) view->web->GoForward();
  }
  return can ? 1 : 0;
}

extern "C" void nt_page_reload(void *page) {
  PageView *view = pageOf(static_cast<HWND>(page));
  if (view && view->web) view->web->Reload();
  else if (view) retryStart(view);
}

extern "C" void nt_page_late_release(const uint16_t *path) {
  lstrcpynW(g_lateRelease, path ? reinterpret_cast<const wchar_t *>(path) : L"", ARRAYSIZE(g_lateRelease));
}

namespace {
// the browser nt_page_prewarm started for a data folder; held for the run, so its process stays up for the pages after it
ComPtr<ICoreWebView2Environment> g_warmEnv;
bool g_warming = false;
}

extern "C" void nt_page_prewarm(const uint16_t *dataFolder) {
  if (g_warmEnv || g_warming || !dataFolder || !dataFolder[0]) return;
  // a server window can start before any page, so its UI thread may not be an STA yet (comReady)
  HRESULT com = CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);
  if (FAILED(com) && com != RPC_E_CHANGED_MODE) return;
  g_warming = true;
  auto handler = Callback<ICoreWebView2CreateCoreWebView2EnvironmentCompletedHandler>(
      [](HRESULT result, ICoreWebView2Environment *env) -> HRESULT {
        g_warming = false;
        if (SUCCEEDED(result) && env) g_warmEnv = env;
        return S_OK;
      });
  // the same folder and options as a page's own (createEnvironment), so its pages join this browser
  if (FAILED(CreateCoreWebView2EnvironmentWithOptions(nullptr, reinterpret_cast<const wchar_t *>(dataFolder), nullptr, handler.Get()))) {
    g_warming = false;
  }
}

extern "C" void nt_page_start_limit(uint32_t milliseconds, uint32_t lateStart) {
  g_startLimit = milliseconds;
  g_lateStart = lateStart;
}

extern "C" void nt_page_failure_card(void *page, const uint16_t *title, const uint16_t *detail, const uint16_t *button,
                                     uint32_t foreground, uint32_t background) {
  PageView *view = pageOf(static_cast<HWND>(page));
  if (!view) return;
  auto copy = [](wchar_t *&slot, const uint16_t *text) {
    const wchar_t *wide = reinterpret_cast<const wchar_t *>(text);
    if (slot && wide && !wcscmp(slot, wide)) return false;
    if (!slot && !wide) return false;
    free(slot);
    slot = wide ? _wcsdup(wide) : nullptr;
    return true;
  };
  bool changedText = copy(view->cardTitle, title);
  changedText = copy(view->cardDetail, title ? detail : nullptr) || changedText;
  changedText = copy(view->cardButton, title ? button : nullptr) || changedText;
  bool changedLook = view->cardForeground != foreground || view->cardBackground != background;
  view->cardForeground = foreground;
  view->cardBackground = background;
  if (changedText || changedLook || (view->cardTitle != nullptr) != view->cardShown) showCard(view);
}

extern "C" uint32_t nt_page_start_took(void *page) {
  PageView *view = pageOf(static_cast<HWND>(page));
  return view ? static_cast<uint32_t>(view->startTook) : 0;
}

extern "C" int32_t nt_page_history(void *page) {
  PageView *view = pageOf(static_cast<HWND>(page));
  if (!view) return 0;
  return (view->canGoBack ? 1 : 0) | (view->canGoForward ? 2 : 0);
}

namespace {

struct BrowserClear {
  HWND host = nullptr;
  ComPtr<ICoreWebView2Controller> controller;
  nt_browser_cleared_fn done = nullptr;
  void *context = nullptr;
};

void finishClear(BrowserClear *job, HRESULT result) {
  if (job->controller) job->controller->Close();
  if (job->host) DestroyWindow(job->host);
  job->done(job->context, static_cast<int32_t>(result));
  delete job;
}

} // namespace

// the saved profile is reachable only through a web view, so a hidden one is opened on it for the removal
extern "C" void nt_browser_clear(const uint16_t *dataFolder, nt_browser_cleared_fn done, void *context) {
  auto *job = new BrowserClear();
  job->done = done;
  job->context = context;
  job->host = CreateWindowExW(0, L"STATIC", nullptr, WS_POPUP, 0, 0, 1, 1, nullptr, nullptr, GetModuleHandleW(nullptr), nullptr);
  HRESULT com = CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);
  if (!job->host || (FAILED(com) && com != RPC_E_CHANGED_MODE)) return finishClear(job, job->host ? com : E_FAIL);
  auto envHandler = Callback<ICoreWebView2CreateCoreWebView2EnvironmentCompletedHandler>(
      [job](HRESULT result, ICoreWebView2Environment *env) -> HRESULT {
        if (FAILED(result) || !env) {
          finishClear(job, FAILED(result) ? result : E_FAIL);
          return S_OK;
        }
        HRESULT started = env->CreateCoreWebView2Controller(
            job->host, Callback<ICoreWebView2CreateCoreWebView2ControllerCompletedHandler>(
                           [job](HRESULT result, ICoreWebView2Controller *controller) -> HRESULT {
                             if (FAILED(result) || !controller) {
                               finishClear(job, FAILED(result) ? result : E_FAIL);
                               return S_OK;
                             }
                             job->controller = controller;
                             ComPtr<ICoreWebView2> web;
                             ComPtr<ICoreWebView2_13> web13;
                             ComPtr<ICoreWebView2Profile> profile;
                             ComPtr<ICoreWebView2Profile2> profile2;
                             if (FAILED(controller->get_CoreWebView2(&web)) || !web || FAILED(web.As(&web13)) ||
                                 FAILED(web13->get_Profile(&profile)) || FAILED(profile.As(&profile2))) {
                               finishClear(job, E_NOINTERFACE);
                               return S_OK;
                             }
                             HRESULT clearing = profile2->ClearBrowsingDataAll(
                                 Callback<ICoreWebView2ClearBrowsingDataCompletedHandler>([job](HRESULT result) -> HRESULT {
                                   finishClear(job, result);
                                   return S_OK;
                                 }).Get());
                             if (FAILED(clearing)) finishClear(job, clearing);
                             return S_OK;
                           })
                           .Get());
        if (FAILED(started)) finishClear(job, started);
        return S_OK;
      });
  HRESULT started = CreateCoreWebView2EnvironmentWithOptions(nullptr, reinterpret_cast<const wchar_t *>(dataFolder), nullptr, envHandler.Get());
  if (FAILED(started)) finishClear(job, started);
}

extern "C" void nt_page_served_scripts(void *page, int32_t on) {
  if (PageView *view = pageOf(static_cast<HWND>(page))) view->servedScriptsOff = on == 0;
}

extern "C" void nt_page_lock(void *page, int32_t on) {
  PageView *view = pageOf(static_cast<HWND>(page));
  if (view) view->locked = on != 0;
}

extern "C" int32_t nt_page_post(void *page, const uint16_t *json) {
  PageView *view = pageOf(static_cast<HWND>(page));
  if (!view || !view->web || !json) return 0;
  return SUCCEEDED(view->web->PostWebMessageAsJson(reinterpret_cast<const wchar_t *>(json))) ? 1 : 0;
}

extern "C" void nt_page_serve_host(void *page, const uint16_t *host) {
  PageView *view = pageOf(static_cast<HWND>(page));
  if (!view) return;
  if (host) {
    wcsncpy_s(view->servedHost, reinterpret_cast<const wchar_t *>(host), _TRUNCATE);
  } else {
    view->servedHost[0] = 0;
  }
}

extern "C" void nt_page_respond(void *page, int64_t resource, int32_t status, const uint16_t *mime, const uint8_t *data,
                                int32_t length) {
  PageView *view = pageOf(static_cast<HWND>(page));
  if (!view) return;
  PageResource **link = &view->resources;
  while (*link && (*link)->id != resource) link = &(*link)->next;
  PageResource *held = *link;
  if (!held) return;
  *link = held->next;
  ComPtr<ICoreWebView2Environment> env;
  ComPtr<ICoreWebView2_2> web2;
  if (view->web && SUCCEEDED(view->web.As(&web2)) && SUCCEEDED(web2->get_Environment(&env))) {
    ComPtr<IStream> body;
    if (status == 200) body.Attach(SHCreateMemStream(data, static_cast<UINT>(length > 0 ? length : 0)));
    wchar_t headers[384] = L"";
    if (status == 200 && mime) {
      swprintf_s(headers, L"Content-Type: %s%s", reinterpret_cast<const wchar_t *>(mime),
                 view->servedScriptsOff ? L"\r\nContent-Security-Policy: script-src 'none'" : L"");
    }
    ComPtr<ICoreWebView2WebResourceResponse> response;
    if (SUCCEEDED(env->CreateWebResourceResponse(body.Get(), status, status == 200 ? L"OK" : L"Not Found", headers, &response))) {
      held->args->put_Response(response.Get());
    }
  }
  held->deferral->Complete();
  delete held;
}
