#include <winsock2.h>
#include <ws2tcpip.h>
#include <iphlpapi.h>
#include <netioapi.h>

#include "desktop_bridge.h"

#include <flutter/standard_method_codec.h>
#include <wincrypt.h>

#include <string>
#include <vector>

#include "resource.h"
#include "wifi_bridge.h"

namespace {
constexpr UINT kTrayMessage = WM_APP + 32;
constexpr wchar_t kRunKey[] = L"Software\\Microsoft\\Windows\\CurrentVersion\\Run";
constexpr wchar_t kRunName[] = L"AutoLink";
using Value = flutter::EncodableValue;

void ReadDownloadCounters(flutter::MethodResult<Value>& result) {
  MIB_IF_TABLE2* table = nullptr;
  const auto error = GetIfTable2(&table);
  if (error != NO_ERROR) {
    result.Error("traffic_windows", "Could not read network interface counters.",
                 Value(static_cast<int64_t>(error)));
    return;
  }
  const std::unique_ptr<MIB_IF_TABLE2, decltype(&FreeMibTable)> data(table, &FreeMibTable);
  flutter::EncodableList rows;
  for (ULONG i = 0; i < table->NumEntries; ++i) {
    const auto& row = table->Table[i];
    if (row.OperStatus != IfOperStatusUp ||
        !row.InterfaceAndOperStatusFlags.HardwareInterface ||
        (row.Type != IF_TYPE_ETHERNET_CSMACD && row.Type != IF_TYPE_IEEE80211)) {
      continue;
    }
    rows.emplace_back(flutter::EncodableList{
        Value(std::to_string(row.InterfaceLuid.Value)),
        Value(static_cast<int64_t>(row.InOctets)),
    });
  }
  result.Success(Value(std::move(rows)));
}

std::wstring StartupCommand() {
  std::wstring path(32768, L'\0');
  const DWORD length = GetModuleFileNameW(nullptr, path.data(),
                                          static_cast<DWORD>(path.size()));
  if (!length || length >= path.size()) return {};
  path.resize(length);
  return L"\"" + path + L"\" --hidden";
}

bool StartupEnabled() {
  wchar_t value[32768]{};
  DWORD bytes = sizeof(value);
  if (RegGetValueW(HKEY_CURRENT_USER, kRunKey, kRunName, RRF_RT_REG_SZ,
                   nullptr, value, &bytes) != ERROR_SUCCESS) return false;
  return StartupCommand() == value;
}

bool SetStartup(bool enabled) {
  if (!enabled) {
    const LSTATUS status = RegDeleteKeyValueW(HKEY_CURRENT_USER, kRunKey, kRunName);
    return status == ERROR_SUCCESS || status == ERROR_FILE_NOT_FOUND;
  }
  const auto command = StartupCommand();
  // Windows documents a 260-character limit for the Run command line.
  if (command.empty() || command.size() > 259) return false;
  return RegSetKeyValueW(HKEY_CURRENT_USER, kRunKey, kRunName, REG_SZ,
                        command.c_str(), static_cast<DWORD>(
                            (command.size() + 1) * sizeof(wchar_t))) == ERROR_SUCCESS;
}
}  // namespace

DesktopBridge::DesktopBridge(HWND window, flutter::BinaryMessenger* messenger)
    : window_(window),
      taskbar_created_(RegisterWindowMessageW(L"TaskbarCreated")),
      channel_(std::make_unique<flutter::MethodChannel<Value>>(
          messenger, "autolink/desktop", &flutter::StandardMethodCodec::GetInstance())) {
  icon_.cbSize = sizeof(icon_);
  icon_.hWnd = window_;
  icon_.uID = 1;
  icon_.uFlags = NIF_MESSAGE | NIF_ICON | NIF_TIP | NIF_SHOWTIP;
  icon_.uCallbackMessage = kTrayMessage;
  icon_.hIcon = LoadIconW(GetModuleHandleW(nullptr), MAKEINTRESOURCEW(IDI_APP_ICON));
  wcscpy_s(icon_.szTip, L"AutoLink");
  AddTray();
  channel_->SetMethodCallHandler([this](const auto& call, auto result) {
    if (HandleWifiMethod(call, *result)) return;
    const auto& method = call.method_name();
    if (method == "downloadCounters") {
      ReadDownloadCounters(*result);
    } else if (method == "startupEnabled") {
      result->Success(Value(StartupEnabled()));
    } else if (method == "setStartup") {
      const auto* enabled = call.arguments() ? std::get_if<bool>(call.arguments()) : nullptr;
      if (enabled && SetStartup(*enabled)) result->Success();
      else result->Error("startup", "Could not update the Windows Run entry.");
    } else if (method == "protect" || method == "unprotect") {
      const auto* bytes = call.arguments() ?
          std::get_if<std::vector<uint8_t>>(call.arguments()) : nullptr;
      if (!bytes || bytes->empty() || bytes->size() > 1024 * 1024) {
        result->Error("storage", "Invalid profile data.");
        return;
      }
      DATA_BLOB input{static_cast<DWORD>(bytes->size()),
                      const_cast<BYTE*>(bytes->data())};
      DATA_BLOB output{};
      const BOOL ok = method == "protect" ?
          CryptProtectData(&input, L"AutoLink profile", nullptr, nullptr, nullptr,
                           CRYPTPROTECT_UI_FORBIDDEN, &output) :
          CryptUnprotectData(&input, nullptr, nullptr, nullptr, nullptr,
                             CRYPTPROTECT_UI_FORBIDDEN, &output);
      if (ok) {
        result->Success(Value(std::vector<uint8_t>(output.pbData,
                                                   output.pbData + output.cbData)));
        SecureZeroMemory(output.pbData, output.cbData);
        LocalFree(output.pbData);
      } else {
        result->Error("storage", "Windows could not protect or read the profile.");
      }
    } else if (method == "hide") {
      if (!has_tray_) {
        result->Error("tray", "The Windows notification area is unavailable.");
        return;
      }
      ShowWindow(window_, SW_HIDE);
      result->Success();
    } else if (method == "quit") {
      result->Success();
      Quit();
    } else {
      result->NotImplemented();
    }
  });
}

DesktopBridge::~DesktopBridge() {
  channel_->SetMethodCallHandler(nullptr);
  if (has_tray_) Shell_NotifyIconW(NIM_DELETE, &icon_);
}

void DesktopBridge::AddTray() {
  has_tray_ = Shell_NotifyIconW(NIM_ADD, &icon_) != FALSE;
  if (has_tray_) {
    icon_.uVersion = NOTIFYICON_VERSION_4;
    Shell_NotifyIconW(NIM_SETVERSION, &icon_);
  }
}

void DesktopBridge::ShowWindowAndFocus() {
  if (IsIconic(window_)) ShowWindow(window_, SW_RESTORE);
  else ShowWindow(window_, SW_SHOW);
  SetForegroundWindow(window_);
}

void DesktopBridge::Quit() {
  quitting_ = true;
  PostMessageW(window_, WM_CLOSE, 0, 0);
}

std::optional<LRESULT> DesktopBridge::HandleMessage(UINT message, WPARAM wparam,
                                                     LPARAM lparam) {
  if (message == taskbar_created_ && taskbar_created_) {
    AddTray();
    if (!has_tray_) ShowWindowAndFocus();
    return 0;
  }
  if (message == kActivateAutoLink) {
    ShowWindowAndFocus();
    return 0;
  }
  if (message == WM_CLOSE && !quitting_ && has_tray_) {
    ShowWindow(window_, SW_HIDE);
    return 0;
  }
  if (message != kTrayMessage) return std::nullopt;
  const UINT event = LOWORD(lparam);
  if (event == WM_LBUTTONUP || event == NIN_SELECT || event == NIN_KEYSELECT) {
    ShowWindowAndFocus();
  } else if (event == WM_CONTEXTMENU || event == WM_RBUTTONUP) {
    HMENU menu = CreatePopupMenu();
    if (!menu) return 0;
    AppendMenuW(menu, MF_STRING, 1, L"\u6253\u5F00 AutoLink");
    AppendMenuW(menu, MF_STRING, 2, L"\u7ACB\u5373\u68C0\u67E5");
    AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
    AppendMenuW(menu, MF_STRING, 3, L"\u9000\u51FA AutoLink");
    SetMenuDefaultItem(menu, 1, FALSE);
    POINT point{};
    GetCursorPos(&point);
    SetForegroundWindow(window_);
    const UINT choice = TrackPopupMenu(menu, TPM_RETURNCMD | TPM_NONOTIFY |
                                         TPM_RIGHTBUTTON, point.x, point.y, 0,
                                       window_, nullptr);
    DestroyMenu(menu);
    PostMessageW(window_, WM_NULL, 0, 0);
    if (choice == 1) ShowWindowAndFocus();
    if (choice == 2) channel_->InvokeMethod("checkNow", nullptr);
    if (choice == 3) Quit();
  }
  return 0;
}
