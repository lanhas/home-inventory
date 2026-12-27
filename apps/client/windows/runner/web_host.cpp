#include "web_host.h"

#include <shlobj.h>

#include <flutter/standard_method_codec.h>

#include <string_view>
#include <utility>
#include <variant>

namespace {
using flutter::EncodableValue;
using Microsoft::WRL::Callback;
using Microsoft::WRL::ComPtr;

constexpr char kRuntimeError[] =
    "无法启动内置界面，请安装或修复 Microsoft Edge WebView2 Runtime 后重试。";
constexpr char kPageError[] = "内置界面加载失败，请确认使用完整的家有发行包。";

// Windows runner's command-line converter truncates at 32767 characters.
// Photos and inventory snapshots can legitimately be much larger.
std::wstring Wide(const std::string& text) {
  if (text.empty() || text.size() > 64u * 1024u * 1024u ||
      text.find('\0') != std::string::npos) {
    return {};
  }
  const int length = static_cast<int>(text.size());
  const int size = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, text.data(),
                                       length, nullptr, 0);
  if (size <= 0) return {};
  std::wstring result(static_cast<size_t>(size), L'\0');
  if (!MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, text.data(), length,
                           result.data(), size)) {
    return {};
  }
  return result;
}

std::string Utf8(const wchar_t* text) {
  if (!text) return {};
  const int size = WideCharToMultiByte(CP_UTF8, WC_ERR_INVALID_CHARS, text, -1,
                                       nullptr, 0, nullptr, nullptr);
  if (size <= 1 || size > 64 * 1024 * 1024) return {};
  std::string result(static_cast<size_t>(size), '\0');
  if (!WideCharToMultiByte(CP_UTF8, WC_ERR_INVALID_CHARS, text, -1,
                           result.data(), size, nullptr, nullptr)) {
    return {};
  }
  result.pop_back();
  return result;
}

// Optional probe for the Windows package test. Write a fixed marker once.
// Never write page content, channel arguments, or overwrite an existing file.
void ReportReady() {
  wchar_t path[MAX_PATH];
  const DWORD length = GetEnvironmentVariableW(L"JIAYOU_WEB_READY_FILE", path,
                                               MAX_PATH);
  if (length < 4 || length >= MAX_PATH || path[1] != L':' ||
      path[2] != L'\\' || wcschr(path + 2, L':')) {
    return;
  }
  const HANDLE file = CreateFileW(path, GENERIC_WRITE, 0, nullptr, CREATE_NEW,
                                  FILE_ATTRIBUTE_NORMAL, nullptr);
  if (file == INVALID_HANDLE_VALUE) return;
  DWORD written = 0;
  WriteFile(file, "ready", 5, &written, nullptr);
  CloseHandle(file);
}
}  // namespace

WebHost::WebHost(HWND parent, HWND flutter_view,
                 flutter::BinaryMessenger* messenger)
    : parent_(parent),
      flutter_view_(flutter_view),
      channel_(messenger, "app.jiayou/web",
               &flutter::StandardMethodCodec::GetInstance()) {
  channel_.SetMethodCallHandler(
      [this](const flutter::MethodCall<EncodableValue>& call, Result result) {
        const auto* value = std::get_if<std::string>(call.arguments());
        if (!value) {
          result->Error("invalid_argument", "Expected a string");
        } else if (call.method_name() == "mount") {
          Mount(*value, std::move(result));
        } else if (call.method_name() == "deliver") {
          const auto message = Wide(*value);
          if (!web_ || !started_ || message.empty() ||
              FAILED(web_->PostWebMessageAsString(message.c_str()))) {
            result->Error("delivery_failed", "WebView2 is not ready");
          } else {
            result->Success();
          }
        } else {
          result->NotImplemented();
        }
      });
}

WebHost::~WebHost() {
  channel_.SetMethodCallHandler(nullptr);
  if (controller_) controller_->Close();
}

void WebHost::Mount(const std::string& html, Result result) {
  if (pending_ || controller_) {
    result->Error("already_mounted", "Window already has a document");
    return;
  }
  pending_ = std::move(result);
  document_ = Wide(html);
  if (document_.empty() || document_.size() > 1024u * 1024u) {
    Fail(kPageError);
    return;
  }
  PWSTR base = nullptr;
  if (FAILED(SHGetKnownFolderPath(FOLDERID_LocalAppData, KF_FLAG_CREATE,
                                  nullptr, &base))) {
    Fail("无法访问本机应用缓存目录。");
    return;
  }
  const std::wstring profile =
      std::wstring(base) + L"\\app.jiayou.homeInventory\\WebView2";
  CoTaskMemFree(base);

  const HRESULT hr = CreateCoreWebView2EnvironmentWithOptions(
      nullptr, profile.c_str(), nullptr,
      Callback<ICoreWebView2CreateCoreWebView2EnvironmentCompletedHandler>(
          [weak = weak_from_this()](HRESULT status,
                                    ICoreWebView2Environment* environment) -> HRESULT {
            if (auto host = weak.lock()) {
              if (SUCCEEDED(status) && environment) {
                host->CreateController(environment);
              } else {
                host->Fail(kRuntimeError);
              }
            }
            return S_OK;
          }).Get());
  if (FAILED(hr)) Fail(kRuntimeError);
}

void WebHost::CreateController(ICoreWebView2Environment* environment) {
  const HRESULT hr = environment->CreateCoreWebView2Controller(
      parent_,
      Callback<ICoreWebView2CreateCoreWebView2ControllerCompletedHandler>(
          [weak = weak_from_this()](HRESULT status,
                                    ICoreWebView2Controller* controller) -> HRESULT {
            if (auto host = weak.lock()) {
              if (FAILED(status) || !controller) {
                host->Fail(kRuntimeError);
              } else if (FAILED(host->Load(controller))) {
                host->Fail(kPageError);
              }
            }
            return S_OK;
          }).Get());
  if (FAILED(hr)) Fail(kRuntimeError);
}

HRESULT WebHost::Load(ICoreWebView2Controller* controller) {
  controller_ = controller;
  ComPtr<ICoreWebView2Settings> settings;
  if (FAILED(controller_->put_IsVisible(FALSE)) ||
      FAILED(controller_->get_CoreWebView2(&web_)) ||
      FAILED(web_->get_Settings(&settings)) ||
      FAILED(settings->put_AreHostObjectsAllowed(FALSE)) ||
      FAILED(settings->put_AreDevToolsEnabled(FALSE)) ||
      FAILED(settings->put_AreDefaultContextMenusEnabled(FALSE)) ||
      FAILED(settings->put_AreDefaultScriptDialogsEnabled(FALSE)) ||
      FAILED(settings->put_IsStatusBarEnabled(FALSE)) ||
      FAILED(settings->put_IsWebMessageEnabled(TRUE))) {
    return E_FAIL;
  }
  ComPtr<ICoreWebView2Settings4> options;
  if (SUCCEEDED(settings.As(&options))) {
    options->put_AreBrowserAcceleratorKeysEnabled(FALSE);
    options->put_IsPasswordAutosaveEnabled(FALSE);
    options->put_IsGeneralAutofillEnabled(FALSE);
  }
  ComPtr<ICoreWebView2Controller4> drag;
  if (SUCCEEDED(controller_.As(&drag))) drag->put_AllowExternalDrop(FALSE);

  // NavigateToString is the only permitted navigation. Its committed document
  // is about:blank, with no site origin and no access to the installation.
  const auto weak = weak_from_this();
  EventRegistrationToken token{};
  HRESULT hr = web_->add_NavigationStarting(
      Callback<ICoreWebView2NavigationStartingEventHandler>(
          [weak](ICoreWebView2*, ICoreWebView2NavigationStartingEventArgs* args)
              -> HRESULT {
            const auto host = weak.lock();
            if (!host || host->started_ || !host->pending_) {
              return args->put_Cancel(TRUE);
            }
            host->started_ = true;
            return S_OK;
          }).Get(), &token);
  if (FAILED(hr)) return hr;

  hr = web_->add_FrameNavigationStarting(
      Callback<ICoreWebView2NavigationStartingEventHandler>(
          [](ICoreWebView2*, ICoreWebView2NavigationStartingEventArgs* args)
              -> HRESULT { return args->put_Cancel(TRUE); }).Get(), &token);
  if (FAILED(hr)) return hr;

  hr = web_->add_NewWindowRequested(
      Callback<ICoreWebView2NewWindowRequestedEventHandler>(
          [](ICoreWebView2*, ICoreWebView2NewWindowRequestedEventArgs* args)
              -> HRESULT { return args->put_Handled(TRUE); }).Get(), &token);
  if (FAILED(hr)) return hr;

  hr = web_->add_PermissionRequested(
      Callback<ICoreWebView2PermissionRequestedEventHandler>(
          [](ICoreWebView2*, ICoreWebView2PermissionRequestedEventArgs* args)
              -> HRESULT {
            return args->put_State(COREWEBVIEW2_PERMISSION_STATE_DENY);
          }).Get(), &token);
  if (FAILED(hr)) return hr;

  hr = web_->add_WebMessageReceived(
      Callback<ICoreWebView2WebMessageReceivedEventHandler>(
          [weak](ICoreWebView2*, ICoreWebView2WebMessageReceivedEventArgs* args)
              -> HRESULT {
            if (auto host = weak.lock()) host->Receive(args);
            return S_OK;
          }).Get(), &token);
  if (FAILED(hr)) return hr;

  hr = web_->add_NavigationCompleted(
      Callback<ICoreWebView2NavigationCompletedEventHandler>(
          [weak](ICoreWebView2*, ICoreWebView2NavigationCompletedEventArgs* args)
              -> HRESULT {
            if (auto host = weak.lock(); host && host->pending_) {
              BOOL success = FALSE;
              if (SUCCEEDED(args->get_IsSuccess(&success)) && success) {
                host->Complete();
              } else {
                host->Fail(kPageError);
              }
            }
            return S_OK;
          }).Get(), &token);
  if (FAILED(hr)) return hr;
  Resize();
  return web_->NavigateToString(document_.c_str());
}

void WebHost::Receive(ICoreWebView2WebMessageReceivedEventArgs* args) {
  if (!started_ || !web_) return;
  LPWSTR source = nullptr;
  if (FAILED(args->get_Source(&source))) return;
  const bool accepted = source && std::wstring_view(source) == L"about:blank";
  CoTaskMemFree(source);
  if (!accepted) return;

  LPWSTR value = nullptr;
  if (FAILED(args->TryGetWebMessageAsString(&value))) return;
  const std::string message = Utf8(value);
  CoTaskMemFree(value);
  if (message.empty()) return;
  if (message == R"({"type":"ready"})") ReportReady();
  channel_.InvokeMethod("message", std::make_unique<EncodableValue>(message));
}

void WebHost::Complete() {
  if (!pending_ || !controller_) return;
  document_.clear();
  Resize();
  if (FAILED(controller_->put_IsVisible(TRUE))) {
    Fail(kPageError);
    return;
  }
  visible_ = true;
  ShowWindow(flutter_view_, SW_HIDE);
  if (GetForegroundWindow() == parent_) Focus();
  auto reply = std::move(pending_);
  reply->Success();
}

void WebHost::Fail(const std::string& reason) {
  if (!pending_) return;
  document_.clear();
  started_ = false;
  if (controller_) controller_->Close();
  web_.Reset();
  controller_.Reset();
  auto reply = std::move(pending_);
  reply->Error("webview_unavailable", reason);
}

void WebHost::Resize() {
  if (!controller_) return;
  RECT bounds{};
  if (GetClientRect(parent_, &bounds)) controller_->put_Bounds(bounds);
}

void WebHost::Focus() {
  if (visible_) controller_->MoveFocus(COREWEBVIEW2_MOVE_FOCUS_REASON_PROGRAMMATIC);
}

void WebHost::Moved() {
  if (controller_) controller_->NotifyParentWindowPositionChanged();
}
