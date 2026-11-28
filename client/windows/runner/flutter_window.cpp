#include "flutter_window.h"

#include <optional>
#include <shellapi.h>
#include <flutter/standard_method_codec.h>

#include "flutter/generated_plugin_registrant.h"
#include "native_files.h"
#include "resource.h"

namespace {
constexpr UINT kTrayMessage = WM_APP + 5;
constexpr UINT kTrayId = 1;
constexpr UINT kOpen = 110;
constexpr UINT kExit = 111;

const flutter::EncodableValue* Arg(const flutter::EncodableValue* args,
                                   const char* key) {
  const auto* map = args ? std::get_if<flutter::EncodableMap>(args) : nullptr;
  if (!map) return nullptr;
  auto found = map->find(flutter::EncodableValue(key));
  return found == map->end() ? nullptr : &found->second;
}
}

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
  keep_in_tray_ = baroieum::ReadKeepInTray();
  native_channel_ = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
    flutter_controller_->engine()->messenger(), "kr.eumsoft.baroieum/windows",
    &flutter::StandardMethodCodec::GetInstance());
  native_channel_->SetMethodCallHandler([this](const auto& call, auto reply) {
    const auto& method = call.method_name();
    try {
      if (method == "defaultReceiveFolder") {
        auto path = baroieum::DefaultReceiveFolder();
        if (path.empty()) reply->Error("FOLDER_ACCESS_DENIED", "Desktop folder is unavailable.");
        else reply->Success(flutter::EncodableValue(path));
      } else if (method == "validateReceiveFolder") {
        const auto* folder = Arg(call.arguments(), "folderPath");
        const auto* path = folder ? std::get_if<std::string>(folder) : nullptr;
        const auto* create = Arg(call.arguments(), "createIfMissing");
        const auto* create_if_missing = create ? std::get_if<bool>(create) : nullptr;
        if (!path) {
          reply->Error("FOLDER_ACCESS_DENIED", "Explicit local folder is required.");
          return;
        }
        const auto result = baroieum::ValidateReceiveFolder(*path, create_if_missing && *create_if_missing);
        if (!result.error.empty()) reply->Error(result.error, "Receive folder is unavailable.");
        else reply->Success(flutter::EncodableValue(result.path));
      } else if (method == "commitVerifiedFile") {
        const auto* src = Arg(call.arguments(), "temporaryPath");
        const auto* dst = Arg(call.arguments(), "finalPath");
        const auto* source = src ? std::get_if<std::string>(src) : nullptr;
        const auto* dest = dst ? std::get_if<std::string>(dst) : nullptr;
        if (!source || !dest) {
          reply->Error("FOLDER_ACCESS_DENIED", "Explicit staging and destination paths are required.");
          return;
        }
        const auto result = baroieum::CommitVerifiedFile(*source, *dest);
        if (!result.error.empty()) reply->Error(result.error, "Verified file could not be saved.");
        else reply->Success(flutter::EncodableValue(result.path));
      } else if (method == "getWindowPreferences") {
        flutter::EncodableMap prefs;
        prefs[flutter::EncodableValue("keepInTray")] = flutter::EncodableValue(keep_in_tray_);
        prefs[flutter::EncodableValue("startOnLogin")] = flutter::EncodableValue(baroieum::ReadStartOnLogin());
        reply->Success(flutter::EncodableValue(prefs));
      } else if (method == "setKeepInTray" || method == "setStartOnLogin") {
        const auto* arg = Arg(call.arguments(), "enabled");
        const auto* value = arg ? std::get_if<bool>(arg) : nullptr;
        if (!value) { reply->Error("INVALID_PREFERENCE", "Expected enabled: bool."); return; }
        bool ok = method == "setKeepInTray" ? baroieum::WriteKeepInTray(*value)
                                           : baroieum::WriteStartOnLogin(*value);
        if (!ok) { reply->Error("PREFERENCE_IO", "Could not update preference."); return; }
        if (method == "setKeepInTray") {
          keep_in_tray_ = *value;
          if (!keep_in_tray_) RemoveTrayIcon(GetHandle());
        }
        reply->Success(flutter::EncodableValue(*value));
      } else {
        reply->NotImplemented();
      }
    } catch (...) {
      reply->Error("NATIVE_IO", "Windows operation could not be completed.");
    }
  });
  SetChildContent(flutter_controller_->view()->GetNativeWindow());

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
  RemoveTrayIcon(GetHandle());
  if (native_channel_) {
    native_channel_->SetMethodCallHandler(nullptr);
    native_channel_.reset();
  }
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  if (message == WM_CLOSE && keep_in_tray_ && ShowTrayIcon(hwnd)) {
    ShowWindow(hwnd, SW_HIDE);
    return 0;
  }
  if (message == kTrayMessage) {
    if (lparam == WM_LBUTTONDBLCLK || lparam == WM_LBUTTONUP) {
      ShowFromTray(hwnd);
    } else if (lparam == WM_RBUTTONUP || lparam == WM_CONTEXTMENU) {
      POINT pointer{};
      GetCursorPos(&pointer);
      HMENU menu = CreatePopupMenu();
      if (menu) {
        AppendMenuW(menu, MF_STRING, kOpen, L"\uC5F4\uAE30");
        AppendMenuW(menu, MF_STRING, kExit, L"\uC885\uB8CC");
        SetForegroundWindow(hwnd);
        const UINT chosen = TrackPopupMenu(menu, TPM_RETURNCMD | TPM_NONOTIFY | TPM_RIGHTBUTTON,
                                          pointer.x, pointer.y, 0, hwnd, nullptr);
        DestroyMenu(menu);
        if (chosen == kOpen) ShowFromTray(hwnd);
        if (chosen == kExit) {
          RemoveTrayIcon(hwnd);
          DestroyWindow(hwnd);
        }
      }
    }
    return 0;
  }
  static const UINT taskbar_recreated = RegisterWindowMessageW(L"TaskbarCreated");
  if (taskbar_recreated != 0 && message == taskbar_recreated && tray_added_) {
    tray_added_ = false;
    if (!ShowTrayIcon(hwnd)) ShowFromTray(hwnd);
  }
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


bool FlutterWindow::ShowTrayIcon(HWND window) {
  if (tray_added_) return true;
  NOTIFYICONDATAW icon{};
  icon.cbSize = sizeof(icon);
  icon.hWnd = window;
  icon.uID = kTrayId;
  icon.uFlags = NIF_MESSAGE | NIF_ICON | NIF_TIP;
  icon.uCallbackMessage = kTrayMessage;
  icon.hIcon = LoadIconW(GetModuleHandleW(nullptr), MAKEINTRESOURCEW(IDI_APP_ICON));
  wcscpy_s(icon.szTip, L"\uBC14\uB85C\uB3D9\uAE30\uD654");
  tray_added_ = Shell_NotifyIconW(NIM_ADD, &icon) != FALSE;
  return tray_added_;
}

void FlutterWindow::RemoveTrayIcon(HWND window) {
  if (!tray_added_) return;
  NOTIFYICONDATAW icon{};
  icon.cbSize = sizeof(icon);
  icon.hWnd = window;
  icon.uID = kTrayId;
  Shell_NotifyIconW(NIM_DELETE, &icon);
  tray_added_ = false;
}

void FlutterWindow::ShowFromTray(HWND window) {
  ShowWindow(window, SW_RESTORE);
  SetForegroundWindow(window);
  RemoveTrayIcon(window);
}
