#include "flutter_window.h"
#include "../theme_window_messages.h"

#include <optional>
#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>
#include <powrprof.h>
#include <string>

namespace {
using Value = flutter::EncodableValue;
using Map = flutter::EncodableMap;
bool BoolArg(const Map& args, const char* key) {
  auto it = args.find(Value(key));
  return it != args.end() && std::holds_alternative<bool>(it->second) && std::get<bool>(it->second);
}
std::string StringArg(const Map& args, const char* key) {
  auto it = args.find(Value(key));
  return it != args.end() && std::holds_alternative<std::string>(it->second)
      ? std::get<std::string>(it->second) : "";
}
bool IsElevated() {
  HANDLE token = nullptr;
  TOKEN_ELEVATION elevation{};
  DWORD size = 0;
  if (!OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY, &token)) return true;
  bool ok = GetTokenInformation(token, TokenElevation, &elevation, sizeof(elevation), &size) != 0;
  CloseHandle(token);
  return !ok || elevation.TokenIsElevated != 0;
}
std::string DisplayBlocked() {
  SYSTEM_POWER_STATUS power{};
  if (GetSystemPowerStatus(&power) && power.BatteryFlag != 128 && power.BatteryFlag != 255)
    return "笔记本上不提供远程开关屏幕，唤醒可能需要重新登录。";
  GUID* scheme = nullptr;
  DWORD seconds = 0;
  const GUID sub = {0xfea3413e,0x7e05,0x4911,{0x9a,0x71,0x70,0x03,0x31,0xf1,0xc2,0x94}};
  const GUID setting = {0x0e796bdb,0x100d,0x47d6,{0xa2,0xd5,0xf7,0xd2,0xda,0xa5,0x1f,0x51}};
  if (PowerGetActiveScheme(nullptr, &scheme) == ERROR_SUCCESS) {
    PowerReadACValueIndex(nullptr, scheme, &sub, &setting, &seconds);
    LocalFree(scheme);
  }
  return seconds > 0 ? "系统电源设置要求关屏后锁定，请先将控制台锁定显示关闭超时设为 0。" : "";
}
}


#include "flutter/generated_plugin_registrant.h"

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
  host_channel_ = std::make_unique<flutter::MethodChannel<Value>>(
      flutter_controller_->engine()->messenger(), "whale/host",
      &flutter::StandardMethodCodec::GetInstance());
  host_channel_->SetMethodCallHandler([](const flutter::MethodCall<Value>& call,
      std::unique_ptr<flutter::MethodResult<Value>> result) {
    const auto* args = call.arguments() ? std::get_if<Map>(call.arguments()) : nullptr;
    const Map empty;
    const auto& values = args ? *args : empty;
    if (call.method_name() == "state") {
      LASTINPUTINFO input{sizeof(LASTINPUTINFO), 0};
      GetLastInputInfo(&input);
      DWORD session = 0;
      ProcessIdToSessionId(GetCurrentProcessId(), &session);
      auto desktop = OpenInputDesktop(0, FALSE, DESKTOP_READOBJECTS);
      wchar_t name[256] = {};
      DWORD needed = 0;
      bool unlocked = desktop && GetUserObjectInformationW(desktop, UOI_NAME, name, sizeof(name), &needed)
          && _wcsicmp(name, L"Default") == 0;
      if (desktop) CloseDesktop(desktop);
      SYSTEM_POWER_STATUS power{};
      GetSystemPowerStatus(&power);
      wchar_t saved[32768] = {};
      DWORD bytes = sizeof(saved);
      bool auto_start = RegGetValueW(HKEY_CURRENT_USER,
          L"Software\\Microsoft\\Windows\\CurrentVersion\\Run", L"WhaleGirlLauncher",
          RRF_RT_REG_SZ, nullptr, saved, &bytes) == ERROR_SUCCESS;
      wchar_t executable[32768] = {};
      GetModuleFileNameW(nullptr, executable, 32768);
      std::wstring command = L"\"" + std::wstring(executable) + L"\"";
      auto_start = auto_start && command == saved;
      result->Success(Value(Map{
        {Value("locked"), Value(!unlocked)}, {Value("sessionId"), Value(static_cast<int>(session))},
        {Value("idleSeconds"), Value(static_cast<int>((GetTickCount() - input.dwTime) / 1000))},
        {Value("uptimeSeconds"), Value(static_cast<int64_t>(GetTickCount64() / 1000))},
        {Value("isLaptop"), Value(power.BatteryFlag != 128 && power.BatteryFlag != 255)},
        {Value("standardUser"), Value(!IsElevated())}, {Value("autoStart"), Value(auto_start)},
        {Value("displayOffBlockedReason"), Value(DisplayBlocked())}}));
    } else if (call.method_name() == "keepAwake") {
      const auto mode = StringArg(values, "mode");
      if (mode != "off" && mode != "system" && mode != "display") {
        result->Error("invalid", "无效保活模式"); return;
      }
      EXECUTION_STATE flags = ES_CONTINUOUS;
      if (mode != "off") flags |= ES_SYSTEM_REQUIRED;
      if (mode == "display") flags |= ES_DISPLAY_REQUIRED;
      if (!SetThreadExecutionState(flags)) { result->Error("power", "保活申请失败"); return; }
      result->Success();
    } else if (call.method_name() == "autoStart") {
      HKEY key = nullptr;
      auto status = RegCreateKeyExW(HKEY_CURRENT_USER,
          L"Software\\Microsoft\\Windows\\CurrentVersion\\Run", 0, nullptr, 0, KEY_SET_VALUE, nullptr, &key, nullptr);
      if (status != ERROR_SUCCESS) { result->Error("registry", "无法打开启动项"); return; }
      if (BoolArg(values, "enabled")) {
        wchar_t executable[32768] = {};
        GetModuleFileNameW(nullptr, executable, 32768);
        std::wstring command = L"\"" + std::wstring(executable) + L"\"";
        status = RegSetValueExW(key, L"WhaleGirlLauncher", 0, REG_SZ,
            reinterpret_cast<const BYTE*>(command.c_str()), static_cast<DWORD>((command.size() + 1) * sizeof(wchar_t)));
      } else {
        status = RegDeleteValueW(key, L"WhaleGirlLauncher");
        if (status == ERROR_FILE_NOT_FOUND) status = ERROR_SUCCESS;
      }
      RegCloseKey(key);
      if (status != ERROR_SUCCESS) { result->Error("registry", "启动项保存失败"); return; }
      result->Success();
    } else if (call.method_name() == "wakeDisplay") {
      const auto reason = DisplayBlocked();
      if (!reason.empty()) { result->Error("blocked", reason); return; }
      if (!BoolArg(values, "allowed")) { result->Error("blocked", "远程屏幕控制未开启"); return; }
      SetThreadExecutionState(ES_DISPLAY_REQUIRED);
      INPUT input{};
      input.type = INPUT_MOUSE;
      input.mi.dx = 1;
      input.mi.dwFlags = MOUSEEVENTF_MOVE;
      SendInput(1, &input, sizeof(input));
      input.mi.dx = -1;
      SendInput(1, &input, sizeof(input));
      result->Success();
    } else if (call.method_name() == "displayOff") {
      const auto reason = DisplayBlocked();
      if (!reason.empty()) { result->Error("blocked", reason); return; }
      if (!BoolArg(values, "allowed") || StringArg(values, "keepAwake") == "display") {
        result->Error("blocked", "请开启屏幕控制并关闭防关屏保活"); return;
      }
      PostMessageW(HWND_BROADCAST, WM_SYSCOMMAND, SC_MONITORPOWER, 2);
      result->Success();
    } else {
      result->NotImplemented();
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
  SetThreadExecutionState(ES_CONTINUOUS);
  host_channel_.reset();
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
    // 只有未被插件拦截的关闭请求才会进入 DefWindowProc。销毁子窗口时
    // WebView2 可能同步触发创建失败回调，不能等到 WM_DESTROY 才停止接收。
    if (message == WM_CLOSE) {
      flutter_controller_->HandleTopLevelWindowProc(
          hwnd, whale_theme::kClosingWindow, 0, 0);
    }
  }

  switch (message) {
    case WM_FONTCHANGE:
      flutter_controller_->engine()->ReloadSystemFonts();
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
