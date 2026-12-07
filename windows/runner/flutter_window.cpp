#include "flutter_window.h"

#include <imm.h>

#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>

#include <cstdio>
#include <memory>
#include <optional>
#include <string>

#include "flutter/generated_plugin_registrant.h"

#pragma comment(lib, "imm32.lib")

namespace {

std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> g_ime_channel;

// 读取当前焦点窗口的输入法状态，供备注区判断 IME 是否失联。
flutter::EncodableMap BuildImeStatus() {
  HWND focus = GetFocus();
  bool has_context = false;
  bool open = false;
  bool native_mode = false;
  DWORD conversion = 0;
  DWORD sentence = 0;
  if (focus != nullptr) {
    HIMC himc = ImmGetContext(focus);
    if (himc != nullptr) {
      has_context = true;
      open = ImmGetOpenStatus(himc) != FALSE;
      if (ImmGetConversionStatus(himc, &conversion, &sentence) != FALSE) {
        native_mode = (conversion & IME_CMODE_NATIVE) != 0;
      }
      ImmReleaseContext(focus, himc);
    }
  }
  char conversion_text[16] = {};
  char sentence_text[16] = {};
  char hkl_text[24] = {};
  std::snprintf(conversion_text, sizeof(conversion_text), "0x%08lX",
                static_cast<unsigned long>(conversion));
  std::snprintf(sentence_text, sizeof(sentence_text), "0x%08lX",
                static_cast<unsigned long>(sentence));
  std::snprintf(hkl_text, sizeof(hkl_text), "0x%08lX",
                static_cast<unsigned long>(
                    reinterpret_cast<ULONG_PTR>(GetKeyboardLayout(0))));
  return flutter::EncodableMap{
      {flutter::EncodableValue("hasContext"),
       flutter::EncodableValue(has_context)},
      {flutter::EncodableValue("open"), flutter::EncodableValue(open)},
      {flutter::EncodableValue("nativeMode"),
       flutter::EncodableValue(native_mode)},
      {flutter::EncodableValue("conversion"),
       flutter::EncodableValue(std::string(conversion_text))},
      {flutter::EncodableValue("sentence"),
       flutter::EncodableValue(std::string(sentence_text))},
      {flutter::EncodableValue("hkl"),
       flutter::EncodableValue(std::string(hkl_text))},
      {flutter::EncodableValue("focusHwnd"),
       flutter::EncodableValue(
           static_cast<int64_t>(reinterpret_cast<intptr_t>(focus)))},
  };
}

}  // namespace

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

FlutterWindow::~FlutterWindow() {}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  RECT frame = GetClientArea();

  // The size here must match the window dimensions to avoid unnecessary surface
  // creation / destruction in the startup path.
  flutter_controller_ = std::make_unique<flutter::FlutterViewController>(
      frame.right - frame.left, frame.bottom - frame.top, project_);
  // Ensure that basic setup of the controller was successful.
  if (!flutter_controller_->engine() || !flutter_controller_->view()) {
    return false;
  }
  RegisterPlugins(flutter_controller_->engine());
  SetChildContent(flutter_controller_->view()->GetNativeWindow());

  // 备注区 IME 自检通道：查询当前焦点窗口的输入法状态。
  g_ime_channel =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(), "gm_hub/ime_diagnostics",
          &flutter::StandardMethodCodec::GetInstance());
  g_ime_channel->SetMethodCallHandler(
      [](const flutter::MethodCall<flutter::EncodableValue>& call,
         std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
             result) {
        if (call.method_name() == "status") {
          result->Success(flutter::EncodableValue(BuildImeStatus()));
        } else {
          result->NotImplemented();
        }
      });

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    this->Show();
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::OnDestroy() {
  g_ime_channel.reset();
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  // Give Flutter, including plugins, an opportunity to handle window messages.
  if (flutter_controller_) {
    std::optional<LRESULT> result =
        flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                      lparam);
    if (result) {
      return *result;
    }
  }

  switch (message) {
    case WM_FONTCHANGE:
      flutter_controller_->engine()->ReloadSystemFonts();
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
