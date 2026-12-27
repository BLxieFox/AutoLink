#ifndef RUNNER_DESKTOP_BRIDGE_H_
#define RUNNER_DESKTOP_BRIDGE_H_

#include "network_island.h"
#include <windows.h>
#include <shellapi.h>

#include <flutter/binary_messenger.h>
#include <flutter/encodable_value.h>
#include <flutter/method_channel.h>

#include <memory>
#include <optional>
#include <string>

inline constexpr wchar_t kAutoLinkWindowClass[] = L"AutoLink.Desktop.Window";
inline constexpr UINT kActivateAutoLink = WM_APP + 31;

class DesktopBridge {
 public:
  DesktopBridge(HWND window, flutter::BinaryMessenger* messenger);
  ~DesktopBridge();
  bool HasTray() const { return has_tray_; }
  std::optional<LRESULT> HandleMessage(UINT message, WPARAM wparam,
                                       LPARAM lparam);

 private:
  bool UpdateOverlay(const std::string& down, const std::string& up);
  void AddTray();
  void ShowWindowAndFocus();
  void Quit();
  HWND window_;
  HWND overlay_ = nullptr;
  NetworkIsland island_;
  UINT taskbar_created_;
  NOTIFYICONDATAW icon_{};
  bool has_tray_ = false;
  bool quitting_ = false;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> channel_;
};

#endif
