// Copyright 2026, Mozc Custom Contributors.
// All rights reserved.
//
// Redistribution and use in source and binary forms, with or without
// modification, are permitted provided that the following conditions are
// met:
//
//     * Redistributions of source code must retain the above copyright
// notice, this list of conditions and the following disclaimer.
//     * Redistributions in binary form must reproduce the above
// copyright notice, this list of conditions and the following disclaimer
// in the documentation and/or other materials provided with the
// distribution.
//     * Neither the name of the copyright holder nor the names of its
// contributors may be used to endorse or promote products derived from
// this software without specific prior written permission.
//
// THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS
// "AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT
// LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR
// A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT
// OWNER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL,
// SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT
// LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE,
// DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY
// THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
// (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
// OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.

#include "win32/base/preedit_window_config.h"

#include <aclapi.h>
#include <wil/resource.h>
#include <windows.h>

#include <optional>
#include <string>

#include "absl/strings/string_view.h"
#include "base/file_util.h"
#include "base/win32/wide_char.h"
#include "base/win32/win_sandbox.h"
#include "testing/gunit.h"
#include "testing/mozctest.h"

namespace mozc {
namespace win32 {
namespace {

class InMemoryPreeditWindowConfigStorage final
    : public PreeditWindowConfigStorage {
 public:
  std::optional<std::string> Read() const override { return content_; }

  bool Write(absl::string_view content) override {
    if (!allow_write_) {
      return false;
    }
    content_ = std::string(content);
    return true;
  }

  void set_allow_write(bool allow_write) { allow_write_ = allow_write; }

 private:
  std::optional<std::string> content_;
  bool allow_write_ = true;
};

bool HasAllApplicationPackagesReadAce(const std::wstring& path) {
  Sid all_application_packages(WinBuiltinAnyPackageSid);
  PACL dacl = nullptr;
  wil::unique_hlocal_security_descriptor security_descriptor;
  if (::GetNamedSecurityInfoW(path.c_str(), SE_FILE_OBJECT,
                              DACL_SECURITY_INFORMATION, nullptr, nullptr,
                              &dacl, nullptr,
                              security_descriptor.put()) != ERROR_SUCCESS ||
      dacl == nullptr) {
    return false;
  }

  constexpr ACCESS_MASK kExpectedMask =
      FILE_GENERIC_READ | FILE_READ_ATTRIBUTES | FILE_READ_DATA |
      FILE_READ_EA | READ_CONTROL | SYNCHRONIZE;

  for (DWORD i = 0; i < dacl->AceCount; ++i) {
    void* ace = nullptr;
    if (!::GetAce(dacl, i, &ace)) {
      continue;
    }
    if (static_cast<const ACE_HEADER*>(ace)->AceType !=
        ACCESS_ALLOWED_ACE_TYPE) {
      continue;
    }
    auto* allowed_ace = static_cast<ACCESS_ALLOWED_ACE*>(ace);
    if (::EqualSid(&allowed_ace->SidStart,
                   all_application_packages.GetPSID()) &&
        (allowed_ace->Mask & kExpectedMask) == kExpectedMask) {
      return true;
    }
  }
  return false;
}

TEST(PreeditWindowConfigTest, ParseAndFormatMode) {
  EXPECT_EQ(ParsePreeditWindowMode("auto"), PreeditWindowMode::kAuto);
  EXPECT_EQ(ParsePreeditWindowMode("AUTO"), PreeditWindowMode::kAuto);
  EXPECT_EQ(ParsePreeditWindowMode("  Auto \r\n"), PreeditWindowMode::kAuto);
  EXPECT_EQ(ParsePreeditWindowMode("always"), PreeditWindowMode::kAlways);
  EXPECT_EQ(ParsePreeditWindowMode("Always"), PreeditWindowMode::kAlways);
  EXPECT_EQ(ParsePreeditWindowMode("off"), PreeditWindowMode::kOff);
  EXPECT_EQ(ParsePreeditWindowMode("OFF"), PreeditWindowMode::kOff);
  EXPECT_EQ(ParsePreeditWindowMode("unknown"), PreeditWindowMode::kAuto);
  EXPECT_EQ(ParsePreeditWindowMode(""), PreeditWindowMode::kAuto);

  EXPECT_EQ(PreeditWindowModeToString(PreeditWindowMode::kAuto), "auto");
  EXPECT_EQ(PreeditWindowModeToString(PreeditWindowMode::kAlways), "always");
  EXPECT_EQ(PreeditWindowModeToString(PreeditWindowMode::kOff), "off");
}

TEST(PreeditWindowConfigTest, NormalizeProcessName) {
  EXPECT_EQ(NormalizeProcessName("WindowsTerminal.exe"), "windowsterminal.exe");
  EXPECT_EQ(
      NormalizeProcessName(
          "  C:\\Program Files\\Microsoft VS Code\\Code - Insiders.exe  "),
      "code - insiders.exe");
  EXPECT_EQ(NormalizeProcessName("C:/Windows/System32/CMD.EXE"), "cmd.exe");
  EXPECT_EQ(NormalizeProcessName(L"C:\\Tools\\WezTerm-GUI.EXE"),
            "wezterm-gui.exe");
  EXPECT_EQ(NormalizeProcessName("C:\\Trailing\\Slash\\"), "");
  EXPECT_EQ(NormalizeProcessName("   "), "");
  EXPECT_EQ(NormalizeProcessName(""), "");
}

TEST(PreeditWindowConfigTest, DefaultTargetProcesses) {
  // Terminals
  EXPECT_TRUE(IsDefaultPreeditWindowTargetProcess("windowsterminal.exe"));
  EXPECT_TRUE(IsDefaultPreeditWindowTargetProcess("WindowsTerminal.EXE"));
  EXPECT_TRUE(IsDefaultPreeditWindowTargetProcess(
      "C:\\Program Files\\WindowsApps\\WT\\WindowsTerminal.exe"));
  EXPECT_TRUE(IsDefaultPreeditWindowTargetProcess("wezterm-gui.exe"));
  EXPECT_TRUE(IsDefaultPreeditWindowTargetProcess("wezterm.exe"));
  EXPECT_TRUE(IsDefaultPreeditWindowTargetProcess("alacritty.exe"));
  EXPECT_TRUE(IsDefaultPreeditWindowTargetProcess("ghostty.exe"));
  EXPECT_TRUE(IsDefaultPreeditWindowTargetProcess("pwsh.exe"));
  EXPECT_TRUE(IsDefaultPreeditWindowTargetProcess("powershell.exe"));
  EXPECT_TRUE(IsDefaultPreeditWindowTargetProcess("cmd.exe"));
  EXPECT_TRUE(IsDefaultPreeditWindowTargetProcess("conhost.exe"));
  EXPECT_TRUE(IsDefaultPreeditWindowTargetProcess("mintty.exe"));
  EXPECT_TRUE(IsDefaultPreeditWindowTargetProcess("hyper.exe"));
  EXPECT_TRUE(IsDefaultPreeditWindowTargetProcess("tabby.exe"));
  EXPECT_TRUE(IsDefaultPreeditWindowTargetProcess("rio.exe"));
  EXPECT_TRUE(IsDefaultPreeditWindowTargetProcess("warp.exe"));

  // IDEs / editors with integrated terminals
  EXPECT_TRUE(IsDefaultPreeditWindowTargetProcess("code.exe"));
  EXPECT_TRUE(IsDefaultPreeditWindowTargetProcess("Code - Insiders.exe"));
  EXPECT_TRUE(IsDefaultPreeditWindowTargetProcess("cursor.exe"));
  EXPECT_TRUE(IsDefaultPreeditWindowTargetProcess("windsurf.exe"));
  EXPECT_TRUE(IsDefaultPreeditWindowTargetProcess("antigravity.exe"));
  EXPECT_TRUE(IsDefaultPreeditWindowTargetProcess("studio64.exe"));
  EXPECT_TRUE(IsDefaultPreeditWindowTargetProcess("zed.exe"));

  // Non-default apps
  EXPECT_FALSE(IsDefaultPreeditWindowTargetProcess(""));
  EXPECT_FALSE(IsDefaultPreeditWindowTargetProcess("notepad.exe"));
  EXPECT_FALSE(IsDefaultPreeditWindowTargetProcess("chrome.exe"));
  EXPECT_FALSE(IsDefaultPreeditWindowTargetProcess("msedge.exe"));
}

TEST(PreeditWindowConfigTest, ShouldShowPrecedence) {
  // Intentionally include mixed-case names to ensure case-insensitive matching.
  const ProcessNameSet additional = {"CustomTerm.exe", "Both.exe"};
  const ProcessNameSet excluded = {"WindowsTerminal.exe", "both.exe"};

  // kOff always hides.
  EXPECT_FALSE(ShouldShowPreeditWindow("pwsh.exe", PreeditWindowMode::kOff,
                                       additional, excluded));
  EXPECT_FALSE(ShouldShowPreeditWindow("customterm.exe",
                                       PreeditWindowMode::kOff, additional,
                                       excluded));

  // kAlways always shows (even for excluded or empty process name).
  EXPECT_TRUE(ShouldShowPreeditWindow("notepad.exe", PreeditWindowMode::kAlways,
                                      additional, excluded));
  EXPECT_TRUE(ShouldShowPreeditWindow("windowsterminal.exe",
                                      PreeditWindowMode::kAlways, additional,
                                      excluded));
  EXPECT_TRUE(ShouldShowPreeditWindow("", PreeditWindowMode::kAlways,
                                      additional, excluded));

  // kAuto: excluded takes precedence over additional and built-in defaults.
  EXPECT_FALSE(ShouldShowPreeditWindow("WINDOWSTERMINAL.EXE",
                                       PreeditWindowMode::kAuto, additional,
                                       excluded));
  EXPECT_FALSE(ShouldShowPreeditWindow("BOTH.EXE", PreeditWindowMode::kAuto,
                                       additional, excluded));
  EXPECT_TRUE(ShouldShowPreeditWindow("customterm.exe",
                                      PreeditWindowMode::kAuto, additional,
                                      excluded));
  EXPECT_TRUE(ShouldShowPreeditWindow("C:\\Tools\\CustomTerm.EXE",
                                      PreeditWindowMode::kAuto, additional,
                                      excluded));
  EXPECT_TRUE(ShouldShowPreeditWindow("ghostty.exe", PreeditWindowMode::kAuto,
                                      additional, excluded));
  EXPECT_FALSE(ShouldShowPreeditWindow("notepad.exe", PreeditWindowMode::kAuto,
                                       additional, excluded));
  EXPECT_FALSE(ShouldShowPreeditWindow("", PreeditWindowMode::kAuto, additional,
                                       excluded));
}

TEST(PreeditWindowConfigTest, ParseAndSerializeConfig) {
  const std::string raw =
      "\xEF\xBB\xBF"
      "# Comment line\r\n"
      "; Another comment\r\n"
      "invalid line without equals\r\n"
      "unknown_key=ignored\r\n"
      "MODE = always\r\n"
      "additional = C:\\Apps\\MyTerm.EXE\r\n"
      "additional = myterm.exe\r\n"
      "additional =   \r\n"
      "excluded = WindowsTerminal.exe\r\n"
      "excluded = Code - Insiders.exe\r\n";

  const PreeditWindowConfigData parsed = ParsePreeditWindowConfig(raw);
  EXPECT_EQ(parsed.mode, PreeditWindowMode::kAlways);
  EXPECT_EQ(parsed.additional_processes, ProcessNameSet({"myterm.exe"}));
  EXPECT_EQ(parsed.excluded_processes,
            ProcessNameSet({"code - insiders.exe", "windowsterminal.exe"}));

  const std::string serialized = SerializePreeditWindowConfig(parsed);
  EXPECT_EQ(serialized,
            "mode=always\n"
            "additional=myterm.exe\n"
            "excluded=code - insiders.exe\n"
            "excluded=windowsterminal.exe\n");
  EXPECT_EQ(ParsePreeditWindowConfig(serialized), parsed);
}

TEST(PreeditWindowConfigTest, InMemoryStoragePersistenceAndToggle) {
  InMemoryPreeditWindowConfigStorage storage;
  PreeditWindowConfig config(&storage);

  // Default mode is kAuto when storage is empty.
  EXPECT_EQ(config.LoadMode(), PreeditWindowMode::kAuto);
  EXPECT_TRUE(config.ShouldShowForProcess("WindowsTerminal.exe"));
  EXPECT_TRUE(config.ShouldShowForProcess(L"C:\\Tools\\pwsh.exe"));
  EXPECT_FALSE(config.ShouldShowForProcess("notepad.exe"));

  // Switch to kAlways and kOff.
  EXPECT_TRUE(config.SaveMode(PreeditWindowMode::kAlways));
  EXPECT_EQ(config.LoadMode(), PreeditWindowMode::kAlways);
  EXPECT_TRUE(config.ShouldShowForProcess("notepad.exe"));

  EXPECT_TRUE(config.SaveMode(PreeditWindowMode::kOff));
  EXPECT_EQ(config.LoadMode(), PreeditWindowMode::kOff);
  EXPECT_FALSE(config.ShouldShowForProcess("windowsterminal.exe"));

  // Back to kAuto and toggle a default app off then back on (case-insensitive).
  EXPECT_TRUE(config.SaveMode(PreeditWindowMode::kAuto));
  EXPECT_TRUE(config.ToggleProcessInAutoMode("WindowsTerminal.exe"));
  EXPECT_FALSE(config.IsProcessEnabledInAutoMode("windowsterminal.exe"));
  EXPECT_FALSE(config.ShouldShowForProcess(L"WINDOWSTERMINAL.EXE"));
  EXPECT_EQ(config.LoadExcludedProcesses().count("windowsterminal.exe"), 1);

  EXPECT_TRUE(config.ToggleProcessInAutoMode("C:\\WT\\windowsterminal.exe"));
  EXPECT_TRUE(config.IsProcessEnabledInAutoMode("windowsterminal.exe"));
  EXPECT_TRUE(config.ShouldShowForProcess("windowsterminal.exe"));
  EXPECT_EQ(config.LoadExcludedProcesses().count("windowsterminal.exe"), 0);
  EXPECT_EQ(config.LoadAdditionalProcesses().count("windowsterminal.exe"), 0);

  // Toggle a non-default app on then back off.
  EXPECT_TRUE(config.ToggleProcessInAutoMode(L"C:\\Tools\\MyCLI.EXE"));
  EXPECT_TRUE(config.IsProcessEnabledInAutoMode("mycli.exe"));
  EXPECT_TRUE(config.ShouldShowForProcess("MyCLI.exe"));
  EXPECT_EQ(config.LoadAdditionalProcesses().count("mycli.exe"), 1);

  // Verify persistence across separate PreeditWindowConfig instances.
  PreeditWindowConfig another_view(&storage);
  EXPECT_TRUE(another_view.ShouldShowForProcess("mycli.exe"));

  EXPECT_TRUE(config.ToggleProcessInAutoMode("MYCLI.EXE"));
  EXPECT_FALSE(config.IsProcessEnabledInAutoMode("mycli.exe"));
  EXPECT_FALSE(config.ShouldShowForProcess("mycli.exe"));
  EXPECT_EQ(config.LoadAdditionalProcesses().count("mycli.exe"), 0);

  // Empty process name cannot be toggled.
  EXPECT_FALSE(config.ToggleProcessInAutoMode(""));
  EXPECT_FALSE(config.ToggleProcessInAutoMode("   "));

  // Simulate write denial (e.g., AppContainer process attempting direct write).
  storage.set_allow_write(false);
  EXPECT_FALSE(config.SaveMode(PreeditWindowMode::kAlways));
  EXPECT_FALSE(config.ToggleProcessInAutoMode("notepad.exe"));
  EXPECT_EQ(config.LoadMode(), PreeditWindowMode::kAuto);
  EXPECT_FALSE(config.IsProcessEnabledInAutoMode("notepad.exe"));
}

class PreeditWindowConfigFileTest : public testing::TestWithTempUserProfile {};

TEST_F(PreeditWindowConfigFileTest, FileStorageRoundTripAndPermissions) {
  FilePreeditWindowConfigStorage storage;
  const std::string resolved_path = storage.ResolvePath();
  ASSERT_FALSE(resolved_path.empty());

  PreeditWindowConfig config(&storage);
  EXPECT_EQ(config.LoadMode(), PreeditWindowMode::kAuto);
  EXPECT_TRUE(config.ShouldShowForProcess("windowsterminal.exe"));
  EXPECT_FALSE(config.ShouldShowForProcess("notepad.exe"));

  EXPECT_TRUE(config.ToggleProcessInAutoMode("WindowsTerminal.exe"));
  EXPECT_TRUE(config.ToggleProcessInAutoMode("CustomShell.exe"));
  EXPECT_TRUE(config.SaveMode(PreeditWindowMode::kAuto));

  EXPECT_TRUE(FileUtil::FileExists(resolved_path).ok());

  // Verify file is not hidden so users can inspect or edit it directly.
  const std::wstring wpath = Utf8ToWide(resolved_path);
  const DWORD attrs = ::GetFileAttributesW(wpath.c_str());
  ASSERT_NE(attrs, INVALID_FILE_ATTRIBUTES);
  EXPECT_EQ(attrs & FILE_ATTRIBUTE_HIDDEN, 0);

  // Verify ALL APPLICATION PACKAGES read ACE is present for AppContainer read.
  EXPECT_TRUE(HasAllApplicationPackagesReadAce(wpath));

  // Default-constructed PreeditWindowConfig reads the same user profile file.
  PreeditWindowConfig reloaded;
  EXPECT_EQ(reloaded.LoadMode(), PreeditWindowMode::kAuto);
  EXPECT_FALSE(reloaded.ShouldShowForProcess("windowsterminal.exe"));
  EXPECT_TRUE(reloaded.ShouldShowForProcess("customshell.exe"));
  EXPECT_EQ(reloaded.LoadExcludedProcesses(),
            ProcessNameSet({"windowsterminal.exe"}));
  EXPECT_EQ(reloaded.LoadAdditionalProcesses(),
            ProcessNameSet({"customshell.exe"}));
}

TEST(PreeditWindowConfigTest, FallbackStorageUsesFallbackOnlyWhenPrimaryFails) {
  InMemoryPreeditWindowConfigStorage primary;
  int fallback_calls = 0;
  std::string fallback_written;

  FallbackPreeditWindowConfigStorage storage(
      &primary, [&](absl::string_view content) {
        ++fallback_calls;
        fallback_written = std::string(content);
        primary.Write(content);
        return true;
      });
  PreeditWindowConfig config(&storage);

  // Direct write succeeds: fallback must not be called.
  EXPECT_TRUE(config.SaveMode(PreeditWindowMode::kAlways));
  EXPECT_EQ(fallback_calls, 0);
  EXPECT_EQ(config.LoadMode(), PreeditWindowMode::kAlways);

  // Direct write denied: fallback handles persistence.
  primary.set_allow_write(false);
  FallbackPreeditWindowConfigStorage denied_storage(
      &primary, [&](absl::string_view content) {
        ++fallback_calls;
        fallback_written = std::string(content);
        primary.set_allow_write(true);
        const bool ok = primary.Write(content);
        primary.set_allow_write(false);
        return ok;
      });
  PreeditWindowConfig denied_config(&denied_storage);
  EXPECT_TRUE(denied_config.SaveMode(PreeditWindowMode::kOff));
  EXPECT_EQ(fallback_calls, 1);
  EXPECT_EQ(denied_config.LoadMode(), PreeditWindowMode::kOff);
  EXPECT_FALSE(fallback_written.empty());

  // Both primary and fallback fail: SaveMode returns false.
  FallbackPreeditWindowConfigStorage failing_storage(
      &primary, [](absl::string_view) { return false; });
  PreeditWindowConfig failing_config(&failing_storage);
  EXPECT_FALSE(failing_config.SaveMode(PreeditWindowMode::kAuto));
  EXPECT_EQ(failing_config.LoadMode(), PreeditWindowMode::kOff);
}

}  // namespace
}  // namespace win32
}  // namespace mozc
