#include <flutter/dart_project.h>
#include <windows.h>

#include <algorithm>

#include "desktop_bridge.h"
#include "flutter_window.h"
#include "utils.h"

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  auto arguments = GetCommandLineArguments();
  const bool hidden = std::find(arguments.begin(), arguments.end(), "--hidden") !=
                      arguments.end();
  const HANDLE mutex = CreateMutexW(nullptr, FALSE, L"Local\\AutoLink.Desktop.Instance");
  if (!mutex) return EXIT_FAILURE;
  if (GetLastError() == ERROR_ALREADY_EXISTS) {
    if (!hidden) {
      for (int attempt = 0; attempt < 20; ++attempt) {
        const auto existing = FindWindowW(kAutoLinkWindowClass, nullptr);
        if (existing) {
          DWORD pid = 0;
          GetWindowThreadProcessId(existing, &pid);
          AllowSetForegroundWindow(pid);
          PostMessageW(existing, kActivateAutoLink, 0, 0);
          break;
        }
        Sleep(100);
      }
    }
    CloseHandle(mutex);
    return EXIT_SUCCESS;
  }
  if (!AttachConsole(ATTACH_PARENT_PROCESS) && IsDebuggerPresent()) {
    CreateAndAttachConsole();
  }
  const HRESULT com = CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);
  int code = EXIT_SUCCESS;
  {
    flutter::DartProject project(L"data");
    // Prefer the lower-memory desktop renderer for this always-on utility.
    project.set_impeller_switch(flutter::ImpellerSwitch::Disabled);
    project.set_gpu_preference(flutter::GpuPreference::LowPowerPreference);
    project.set_dart_entrypoint_arguments(std::move(arguments));
    FlutterWindow window(project, hidden);
    if (!window.Create(L"AutoLink", {85, 60}, {1220, 820})) {
      code = EXIT_FAILURE;
    } else {
      window.SetQuitOnClose(true);
      MSG msg;
      while (GetMessageW(&msg, nullptr, 0, 0) > 0) {
        TranslateMessage(&msg);
        DispatchMessageW(&msg);
      }
    }
  }
  if (SUCCEEDED(com)) CoUninitialize();
  CloseHandle(mutex);
  return code;
}
