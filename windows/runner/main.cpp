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
  // plugins.
  ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);

  flutter::DartProject project(L"data");

  std::vector<std::string> command_line_arguments =
      GetCommandLineArguments();

  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));

  FlutterWindow window(project);
  Win32Window::Point origin(10, 10);
  Win32Window::Size size(1280, 720);
  if (!window.Create(L"Paradise", origin, size)) {
    return EXIT_FAILURE;
  }
  window.SetQuitOnClose(true);

  ::MSG msg;
  while (::GetMessage(&msg, nullptr, 0, 0)) {
    ::TranslateMessage(&msg);
    ::DispatchMessage(&msg);
  }

  ::CoUninitialize();
  return EXIT_SUCCESS;
}
