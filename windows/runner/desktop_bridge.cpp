#include <winsock2.h>
#include <ws2tcpip.h>
#include <iphlpapi.h>
#include <netioapi.h>

#include "desktop_bridge.h"

#include <flutter/standard_method_codec.h>
#include <wincrypt.h>
#include <commdlg.h>
#include <tlhelp32.h>

#include <string>
#include <vector>

#include "resource.h"
#include "utils.h"
#include "wifi_bridge.h"

namespace {
constexpr UINT kTrayMessage = WM_APP + 32;
constexpr UINT_PTR kReleaseHeapTimer = 0x414C;
constexpr wchar_t kRunKey[] = L"Software\\Microsoft\\Windows\\CurrentVersion\\Run";
constexpr wchar_t kRunName[] = L"AutoLink";
using Value = flutter::EncodableValue;

std::string SteamInstallPath() {
  wchar_t path[32768]{};
  DWORD bytes = sizeof(path);
  if (RegGetValueW(HKEY_CURRENT_USER, L"Software\\Valve\\Steam", L"SteamPath",
                   RRF_RT_REG_SZ, nullptr, path, &bytes) == ERROR_SUCCESS && path[0]) {
    return Utf8FromUtf16(path);
  }
  bytes = sizeof(path);
  if (RegGetValueW(HKEY_LOCAL_MACHINE, L"SOFTWARE\\Valve\\Steam", L"InstallPath",
                   RRF_RT_REG_SZ | RRF_SUBKEY_WOW6432KEY, nullptr, path, &bytes) == ERROR_SUCCESS) {
    return Utf8FromUtf16(path);
  }
  return {};
}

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
        Value(static_cast<int64_t>(row.OutOctets)),
    });
  }
  result.Success(Value(std::move(rows)));
}

std::wstring FromUtf8(const std::string& text) {
  if (text.empty() || text.size() > 32768) return {};
  const auto length = static_cast<int>(text.size());
  const int count = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS,
                                       text.data(), length, nullptr, 0);
  if (!count) return {};
  std::wstring wide(count, L'\0');
  MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, text.data(), length,
                     wide.data(), count);
  return wide;
}

IslandStyle ReadIslandStyle(const flutter::EncodableMap& map) {
  IslandStyle style;
  const auto field = map.find(Value("style"));
  if (field == map.end()) return style;
  const auto* values = std::get_if<flutter::EncodableMap>(&field->second);
  if (!values) return style;
  const auto read = [values](const char* name, int& target, int low, int high) {
    const auto it = values->find(Value(name));
    if (it == values->end()) return;
    const auto n = it->second.TryGetLongValue();
    if (n && *n >= low && *n <= high) target = static_cast<int>(*n);
  };
  const auto flag = [values](const char* name, bool& target) {
    const auto it = values->find(Value(name));
    if (it != values->end()) {
      if (const auto* v = std::get_if<bool>(&it->second)) target = *v;
    }
  };
  read("background", style.background, 0, 0xffffff);
  read("foreground", style.foreground, 0, 0xffffff);
  read("accent", style.accent, 0, 0xffffff);
  read("warning", style.warning, 0, 0xffffff);
  read("opacity", style.opacity, 0, 100);
  read("width", style.width, 65, 180);
  read("height", style.height, 75, 180);
  read("font", style.font, 10, 22);
  read("radius", style.radius, 0, 72);
  read("x", style.x, 0, 100);
  read("y", style.y, 0, 100);
  read("seconds", style.seconds, 1, 10);
  flag("bold", style.bold);
  flag("shadow", style.shadow);
  flag("colorful", style.colorful);
  return style;
}

IslandOptions ReadIslandOptions(const flutter::EncodableMap& map) {
  const auto get = [&map](const char* key) -> const Value& {
    static const Value empty;
    const auto it = map.find(Value(key));
    return it == map.end() ? empty : it->second;
  };
  const auto flag = [&get](const char* key) {
    const auto* value = std::get_if<bool>(&get(key));
    return value && *value;
  };
  IslandOptions options;
  options.style = ReadIslandStyle(map);
  options.mode_alerts = flag("modeAlerts");
  options.alerts = flag("alerts");
  options.pinned = flag("pinned");
  options.animations = flag("animations");
  options.since = get("since").TryGetLongValue().value_or(0);
  options.duration = get("duration").TryGetLongValue().value_or(-1);
  if (const auto* text = std::get_if<std::string>(&get("text"))) {
    if (text->size() <= 96) options.text = FromUtf8(*text);
  }
  if (const auto* fields = std::get_if<flutter::EncodableList>(&get("fields"))) {
    for (const auto& item : *fields) {
      if (const auto* name = std::get_if<std::string>(&item)) options.fields.insert(*name);
    }
  }
  return options;
}

// Visit only matching processes in the current Windows session. No paths,
// commands, or process IDs are returned to the Flutter application.
template <class Accept, class Visit>
std::optional<bool> VisitSessionProcesses(Accept accept, Visit visit) {
  DWORD own_session = 0;
  if (!ProcessIdToSessionId(GetCurrentProcessId(), &own_session)) return std::nullopt;
  const HANDLE snapshot = CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0);
  if (snapshot == INVALID_HANDLE_VALUE) return std::nullopt;
  const std::unique_ptr<void, decltype(&CloseHandle)> handle(snapshot, &CloseHandle);
  PROCESSENTRY32W entry{};
  entry.dwSize = sizeof(entry);
  for (BOOL found = Process32FirstW(snapshot, &entry); found;
       found = Process32NextW(snapshot, &entry)) {
    if (!accept(entry)) continue;
    DWORD session = 0;
    if (ProcessIdToSessionId(entry.th32ProcessID, &session) && session == own_session && visit(entry))
      return true;
  }
  if (GetLastError() != ERROR_NO_MORE_FILES) return std::nullopt;
  return false;
}

std::optional<bool> AnyGameRunning(const flutter::EncodableList& rules) {
  std::vector<std::wstring> names;
  for (const auto& item : rules) {
    const auto* name = std::get_if<std::string>(&item);
    if (name && !name->empty()) names.push_back(FromUtf8(*name));
  }
  if (names.empty()) return false;
  return VisitSessionProcesses([&](const PROCESSENTRY32W& entry) {
    for (const auto& name : names) {
      if (CompareStringOrdinal(entry.szExeFile, -1, name.c_str(), -1, TRUE) == CSTR_EQUAL)
        return true;
    }
    return false;
  }, [](const PROCESSENTRY32W&) { return true; });
}

void ListRunningExecutables(flutter::MethodResult<Value>& result) {
  flutter::EncodableList names;
  const auto complete = VisitSessionProcesses([](const PROCESSENTRY32W& entry) {
    return entry.th32ProcessID != GetCurrentProcessId();
  }, [&](const PROCESSENTRY32W& entry) {
    names.emplace_back(Utf8FromUtf16(entry.szExeFile));
    return false;
  });
  if (complete.has_value()) result.Success(Value(std::move(names)));
  else result.Error("games", "Could not scan running processes.");
}

constexpr wchar_t kInstallKey[] =
    L"Software\\Microsoft\\Windows\\CurrentVersion\\Uninstall\\{240F40A2-5F5C-42E9-9894-DA76C6496021}_is1";

std::wstring RunningExecutable() {
  std::wstring path(32768, L'\0');
  const DWORD length = GetModuleFileNameW(nullptr, path.data(), static_cast<DWORD>(path.size()));
  if (!length || length >= path.size()) return {};
  path.resize(length);
  return path;
}

bool IsInstalledInstance() {
  wchar_t folder[32768]{};
  DWORD bytes = sizeof(folder);
  if (RegGetValueW(HKEY_CURRENT_USER, kInstallKey, L"InstallLocation",
      RRF_RT_REG_SZ, nullptr, folder, &bytes) != ERROR_SUCCESS) return false;
  std::wstring installed(folder);
  if (installed.empty()) return false;
  if (installed.back() != L'\\') installed += L'\\';
  installed += L"autolink.exe";
  const auto running = RunningExecutable();
  return !running.empty() &&
      CompareStringOrdinal(installed.c_str(), -1, running.c_str(), -1, TRUE) == CSTR_EQUAL;
}

void PickFile(HWND owner, bool game, flutter::MethodResult<Value>& result) {
  std::wstring path(32768, L'\0');
  OPENFILENAMEW dialog{};
  dialog.lStructSize = sizeof(dialog);
  dialog.hwndOwner = owner;
  dialog.lpstrFilter = game ? L"Windows executables (*.exe)\0*.exe\0"
      : L"Image files (*.jpg;*.jpeg;*.png;*.webp;*.bmp)\0*.jpg;*.jpeg;*.png;*.webp;*.bmp\0";
  dialog.lpstrFile = path.data();
  dialog.nMaxFile = static_cast<DWORD>(path.size());
  dialog.Flags = OFN_EXPLORER | OFN_FILEMUSTEXIST | OFN_PATHMUSTEXIST | OFN_NOCHANGEDIR;
  if (GetOpenFileNameW(&dialog)) result.Success(Value(Utf8FromUtf16(path.c_str())));
  else if (CommDlgExtendedError()) result.Error("picker", "Could not open the file picker.");
  else result.Success();
}

constexpr wchar_t kOverlayClass[] = L"AutoLink.TrafficOverlay";

LRESULT CALLBACK TrafficOverlayProc(HWND window, UINT message, WPARAM wparam,
                                    LPARAM lparam) {
  if (message == WM_NCHITTEST) return HTTRANSPARENT;
  if (message == WM_MOUSEACTIVATE) return MA_NOACTIVATE;
  if (message == WM_PAINT) {
    PAINTSTRUCT paint{};
    HDC dc = BeginPaint(window, &paint);
    RECT rect{};
    GetClientRect(window, &rect);
    const auto dpi = static_cast<int>(GetDpiForWindow(window));
    HBRUSH brush = CreateSolidBrush(RGB(16, 26, 38));
    FillRect(dc, &rect, brush);
    DeleteObject(brush);
    const HFONT font = CreateFontW(-MulDiv(15, dpi, 96), 0, 0, 0, FW_SEMIBOLD,
        FALSE, FALSE, FALSE, DEFAULT_CHARSET, OUT_DEFAULT_PRECIS,
        CLIP_DEFAULT_PRECIS, CLEARTYPE_QUALITY, DEFAULT_PITCH, L"Segoe UI");
    const auto previous = font ? SelectObject(dc, font) : nullptr;
    SetBkMode(dc, TRANSPARENT);
    SetTextColor(dc, RGB(217, 250, 239));
    wchar_t text[128]{};
    GetWindowTextW(window, text, ARRAYSIZE(text));
    rect.left += MulDiv(13, dpi, 96);
    rect.top += MulDiv(8, dpi, 96);
    DrawTextW(dc, text, -1, &rect, DT_LEFT | DT_NOPREFIX);
    if (font) {
      if (previous) SelectObject(dc, previous);
      DeleteObject(font);
    }
    EndPaint(window, &paint);
    return 0;
  }
  return DefWindowProcW(window, message, wparam, lparam);
}

HWND MakeTrafficOverlay() {
  const auto instance = GetModuleHandleW(nullptr);
  WNDCLASSW cls{};
  cls.hInstance = instance;
  cls.lpszClassName = kOverlayClass;
  cls.lpfnWndProc = TrafficOverlayProc;
  if (!RegisterClassW(&cls) && GetLastError() != ERROR_CLASS_ALREADY_EXISTS)
    return nullptr;
  HWND overlay = CreateWindowExW(WS_EX_NOACTIVATE | WS_EX_TOOLWINDOW |
      WS_EX_LAYERED | WS_EX_TRANSPARENT | WS_EX_TOPMOST, kOverlayClass, L"",
      WS_POPUP, 0, 0, 1, 1, nullptr, nullptr, instance, nullptr);
  if (overlay && !SetLayeredWindowAttributes(overlay, 0, 230, LWA_ALPHA)) {
    DestroyWindow(overlay);
    return nullptr;
  }
  return overlay;
}

std::wstring StartupCommand() {
  const auto path = RunningExecutable();
  return path.empty() ? L"" : L"\"" + path + L"\" --hidden";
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
    if (method == "windowVisible") {
      result->Success(Value(IsWindowVisible(window_) != FALSE && !IsIconic(window_)));
    } else if (method == "trayStatus") {
      const auto* text = call.arguments() ? std::get_if<std::string>(call.arguments()) : nullptr;
      if (text) {
        const auto status = FromUtf8(*text);
        if (!status.empty() && status.size() < ARRAYSIZE(icon_.szTip)) {
          wcscpy_s(icon_.szTip, status.c_str());
          if (has_tray_) {
            auto tip = icon_;
            tip.uFlags = NIF_TIP | NIF_SHOWTIP;
            Shell_NotifyIconW(NIM_MODIFY, &tip);
          }
        }
      }
      result->Success();
    } else if (method == "downloadCounters") {
      ReadDownloadCounters(*result);
    } else if (method == "runningExecutables") {
      ListRunningExecutables(*result);
    } else if (method == "steamInstallPath") {
      result->Success(Value(SteamInstallPath()));
    } else if (method == "appInfo") {
      result->Success(Value(flutter::EncodableMap{
        {Value("version"), Value(std::to_string(FLUTTER_VERSION_MAJOR) + "." +
          std::to_string(FLUTTER_VERSION_MINOR) + "." + std::to_string(FLUTTER_VERSION_PATCH))},
        {Value("installed"), Value(IsInstalledInstance())},
      }));
    } else if (method == "anyGameRunning") {
      const auto* rules = call.arguments() ?
          std::get_if<flutter::EncodableList>(call.arguments()) : nullptr;
      const auto running = rules && rules->size() <= 64 ? AnyGameRunning(*rules) : std::nullopt;
      if (running.has_value()) result->Success(Value(*running));
      else result->Error("games", "Could not check running processes.");
    } else if (method == "notifyMode") {
      const auto* game = call.arguments() ? std::get_if<bool>(call.arguments()) : nullptr;
      if (game && island_.NotifyMode(*game)) result->Success();
      else result->Error("island", "Could not display mode.");
    } else if (method == "pickGame" || method == "pickWallpaper") {
      PickFile(window_, method == "pickGame", *result);
    } else if (method == "configureIsland") {
      const auto* args = call.arguments() ?
          std::get_if<flutter::EncodableMap>(call.arguments()) : nullptr;
      if (args && island_.Configure(ReadIslandOptions(*args))) result->Success();
      else result->Error("island", "Could not configure network island.");
    } else if (method == "previewIslandStyle") {
      const auto* args = call.arguments() ?
          std::get_if<flutter::EncodableMap>(call.arguments()) : nullptr;
      if (args) {
        const auto it = args->find(Value("sample"));
        const auto* sample = it == args->end() ? nullptr : std::get_if<std::string>(&it->second);
        if (sample && island_.PreviewStyle(ReadIslandStyle(*args), *sample)) {
          result->Success();
          return;
        }
      }
      result->Error("island", "Could not preview style.");
    } else if (method == "previewIsland") {
      if (island_.Preview()) result->Success();
      else result->Error("island", "Could not preview network island.");
    } else if (method == "islandTraffic") {
      const auto* lines = call.arguments() ?
          std::get_if<flutter::EncodableList>(call.arguments()) : nullptr;
      if (lines && lines->size() == 2) {
        const auto* down = std::get_if<std::string>(&(*lines)[0]);
        const auto* up = std::get_if<std::string>(&(*lines)[1]);
        if (down && up) island_.Traffic(FromUtf8(*down), FromUtf8(*up));
      }
      result->Success();
    } else if (method == "trafficOverlay") {
      const auto* lines = call.arguments() ?
          std::get_if<flutter::EncodableList>(call.arguments()) : nullptr;
      if (!lines) {
        if (overlay_) DestroyWindow(overlay_);
        overlay_ = nullptr;
        result->Success();
        return;
      }
      const auto* down = lines->size() == 2 ? std::get_if<std::string>(&(*lines)[0]) : nullptr;
      const auto* up = lines->size() == 2 ? std::get_if<std::string>(&(*lines)[1]) : nullptr;
      if (!down || !up || down->size() > 32 || up->size() > 32 || !UpdateOverlay(*down, *up))
        result->Error("overlay", "Could not update the traffic overlay.");
      else result->Success();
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
  if (overlay_) DestroyWindow(overlay_);
  if (has_tray_) Shell_NotifyIconW(NIM_DELETE, &icon_);
}

bool DesktopBridge::UpdateOverlay(const std::string& down, const std::string& up) {
  if (!overlay_) overlay_ = MakeTrafficOverlay();
  if (!overlay_) return false;
  const auto text = L"\u2193  " + FromUtf8(down) + L"\r\n\u2191  " + FromUtf8(up);
  wchar_t old_text[128]{};
  GetWindowTextW(overlay_, old_text, ARRAYSIZE(old_text));
  if (text != old_text) {
    SetWindowTextW(overlay_, text.c_str());
    InvalidateRect(overlay_, nullptr, FALSE);
  }
  const POINT origin{};
  MONITORINFO info{};
  info.cbSize = sizeof(info);
  if (!GetMonitorInfoW(MonitorFromPoint(origin, MONITOR_DEFAULTTOPRIMARY), &info)) return false;
  const int dpi = static_cast<int>(GetDpiForWindow(overlay_));
  const int width = MulDiv(158, dpi, 96);
  const int height = MulDiv(55, dpi, 96);
  const int margin = MulDiv(14, dpi, 96);
  const int left = info.rcWork.right - width - margin;
  const int top = info.rcWork.top + margin;
  RECT rect{};
  GetWindowRect(overlay_, &rect);
  if (!IsWindowVisible(overlay_) || rect.left != left || rect.top != top ||
      rect.right - rect.left != width || rect.bottom - rect.top != height) {
    return SetWindowPos(overlay_, HWND_TOPMOST, left, top, width, height,
                        SWP_NOACTIVATE | SWP_SHOWWINDOW) != FALSE;
  }
  return true;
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
  if (message == WM_SHOWWINDOW || message == WM_SIZE) {
    const bool visible = message == WM_SHOWWINDOW
        ? wparam != 0 : (wparam != SIZE_MINIMIZED && IsWindowVisible(window_) != FALSE);
    channel_->InvokeMethod("visibility", std::make_unique<Value>(visible));
    KillTimer(window_, kReleaseHeapTimer);
    if (!visible) SetTimer(window_, kReleaseHeapTimer, 1000, nullptr);
  }
  if (message == WM_TIMER && wparam == kReleaseHeapTimer) {
    KillTimer(window_, kReleaseHeapTimer);
    if (!IsWindowVisible(window_) || IsIconic(window_)) {
      // Return unused native heap blocks after Flutter has dropped the page.
      HEAP_OPTIMIZE_RESOURCES_INFORMATION info{
          HEAP_OPTIMIZE_RESOURCES_CURRENT_VERSION, 0};
      HeapSetInformation(nullptr, HeapOptimizeResources, &info, sizeof(info));
    }
    return 0;
  }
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
