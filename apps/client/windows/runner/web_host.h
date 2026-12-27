#ifndef RUNNER_WEB_HOST_H_
#define RUNNER_WEB_HOST_H_

#include <windows.h>
#include <wrl.h>
#include <WebView2.h>

#include <flutter/encodable_value.h>
#include <flutter/method_channel.h>

#include <memory>
#include <string>

// The bridge is bound to one in-memory, packaged document. The web layer
// never needs a local HTTP server, a directory URL or access to native paths.
class WebHost : public std::enable_shared_from_this<WebHost> {
 public:
  WebHost(HWND parent, HWND flutter_view, flutter::BinaryMessenger* messenger);
  ~WebHost();

  bool visible() const { return visible_; }
  void Focus();
  void Resize();
  void Moved();

 private:
  using Result = std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>;

  void Mount(const std::string& html, Result result);
  void CreateController(ICoreWebView2Environment* environment);
  HRESULT Load(ICoreWebView2Controller* controller);
  void Complete();
  void Fail(const std::string& reason);
  void Receive(ICoreWebView2WebMessageReceivedEventArgs* args);

  const HWND parent_;
  const HWND flutter_view_;
  flutter::MethodChannel<flutter::EncodableValue> channel_;
  Microsoft::WRL::ComPtr<ICoreWebView2Controller> controller_;
  Microsoft::WRL::ComPtr<ICoreWebView2> web_;
  Result pending_;
  std::wstring document_;
  bool started_ = false;
  bool visible_ = false;
};

#endif  // RUNNER_WEB_HOST_H_
