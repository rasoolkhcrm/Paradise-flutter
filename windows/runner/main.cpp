#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <windows.h>

#include "flutter_window.h"
#include "single_instance.h"
#include "utils.h"

// Single instance (audit F-36): a named mutex held for the
// process lifetime. A second launch (autostart + manual, or a
// double-click while running) focuses the existing window and
// exits, so two processes never share the stores with only
// per-isolate locks between them. The handle is deliberately
// never closed; the OS releases it at process exit.
static HANDLE g_single_instance_mutex = nullptr;

static bool FocusExistingInstance() {
  for (int attempt = 0; attempt < 30; attempt++) {
    HWND existing = ::FindWindowW(L"FLUTTER_RUNNER_WIN32_WINDOW", L"Paradise");
    if (existing != nullptr) {
      if (::IsIconic(existing)) {
        ::ShowWindow(existing, SW_RESTORE);
      } else {
        ::ShowWindow(existing, SW_SHOW);
      }
      ::SetForegroundWindow(existing);
      return true;
    }
    // The first instance may still be creating its window.
    ::Sleep(100);
  }
  return false;
}

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  g_single_instance_mutex =
      ::CreateMutexW(nullptr, TRUE, L"Local\\ParadiseSingleInstance");
  if (paradise::ShouldYieldToExistingInstance(
          g_single_instance_mutex != nullptr,
          ::GetLastError() == ERROR_ALREADY_EXISTS)) {
    FocusExistingInstance();
    return EXIT_SUCCESS;
  }
  // Attach to console when present (e.g., 'flutter run') or create a
  // new console when running with a debugger.
  if (!::AttachConsole(ATTACH_PARENT_PROCESS) && ::IsDebuggerPresent()) {
    CreateAndAttachConsole();
  }

  // Initialize COM, so that it is available for use in the library and/or
  // plugins. The result is checked (audit Low, batch 11):
  // RPC_E_CHANGED_MODE means COM is already initialized in
  // another mode (usable, but CoUninitialize must not be
  // called for it); a hard failure exits instead of running
  // plugins on a broken COM apartment.
  const HRESULT com_result =
      ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);
  const bool com_owned = SUCCEEDED(com_result);
  if (FAILED(com_result) && com_result != RPC_E_CHANGED_MODE) {
    return EXIT_FAILURE;
  }

  flutter::DartProject project(L"data");

  std::vector<std::string> command_line_arguments =
      GetCommandLineArguments();

  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));

  FlutterWindow window(project);
  // Persisted window geometry (audit Low, batch 11): the last
  // position/size from HKCU\Software\Paradise\Window, validated
  // against the virtual screen and a sane minimum; defaults
  // to 1280x720 at (10,10) on first run or bad data. Saving
  // happens in Win32Window on close / end of sizing.
  Win32Window::Point origin(10, 10);
  Win32Window::Size size(1280, 720);
  {
    HKEY key = nullptr;
    if (::RegOpenKeyExW(HKEY_CURRENT_USER, L"Software\\Paradise\\Window", 0,
                        KEY_READ, &key) == ERROR_SUCCESS) {
      auto read_dword = [key](const wchar_t* name, DWORD* out) {
        DWORD type = 0;
        DWORD bytes = sizeof(DWORD);
        return ::RegQueryValueExW(key, name, nullptr, &type,
                                  reinterpret_cast<BYTE*>(out),
                                  &bytes) == ERROR_SUCCESS &&
               type == REG_DWORD;
      };
      DWORD x = 0, y = 0, w = 0, h = 0;
      if (read_dword(L"x", &x) && read_dword(L"y", &y) &&
          read_dword(L"width", &w) && read_dword(L"height", &h)) {
        const int vx = ::GetSystemMetrics(SM_XVIRTUALSCREEN);
        const int vy = ::GetSystemMetrics(SM_YVIRTUALSCREEN);
        const int vw = ::GetSystemMetrics(SM_CXVIRTUALSCREEN);
        const int vh = ::GetSystemMetrics(SM_CYVIRTUALSCREEN);
        const int ix = static_cast<int>(x);
        const int iy = static_cast<int>(y);
        if (w >= 800 && h >= 500 && w <= 7680 && h <= 4320 &&
            ix >= vx - 100 && iy >= vy - 100 &&
            ix < vx + vw - 100 && iy < vy + vh - 100) {
          origin = Win32Window::Point(ix, iy);
          size = Win32Window::Size(static_cast<int>(w),
                                   static_cast<int>(h));
        }
      }
      ::RegCloseKey(key);
    }
  }
  if (!window.Create(L"Paradise", origin, size)) {
    return EXIT_FAILURE;
  }
  window.SetQuitOnClose(true);

  ::MSG msg;
  while (::GetMessage(&msg, nullptr, 0, 0)) {
    ::TranslateMessage(&msg);
    ::DispatchMessage(&msg);
  }

  if (com_owned) {
    ::CoUninitialize();
  }
  return EXIT_SUCCESS;
}
