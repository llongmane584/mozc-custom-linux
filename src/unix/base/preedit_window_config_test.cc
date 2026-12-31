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

#include "unix/base/preedit_window_config.h"

#include <filesystem>
#include <optional>
#include <string>

#include "absl/strings/match.h"
#include "absl/strings/str_cat.h"
#include "absl/strings/string_view.h"
#include "base/file/temp_dir.h"
#include "base/file_util.h"
#include "testing/gunit.h"
#include "testing/mozctest.h"

namespace mozc::unix_base {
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

int CountTempFilesInDirectory(const std::string& dir_path) {
  int count = 0;
  for (const auto& entry : std::filesystem::directory_iterator(dir_path)) {
    if (absl::EndsWith(entry.path().filename().string(), ".tmp")) {
      ++count;
    }
  }
  return count;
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

TEST(PreeditWindowConfigTest, NormalizeProgramName) {
  EXPECT_EQ(NormalizeProgramName("GNOME-Terminal-Server"),
            "gnome-terminal-server");
  EXPECT_EQ(NormalizeProgramName("  /usr/bin/Alacritty  "), "alacritty");
  EXPECT_EQ(NormalizeProgramName("/opt/android-studio/bin/studio.sh"),
            "studio.sh");
  EXPECT_EQ(NormalizeProgramName("/usr/bin/"), "");
  EXPECT_EQ(NormalizeProgramName("/"), "");
  EXPECT_EQ(NormalizeProgramName("   "), "");
  EXPECT_EQ(NormalizeProgramName(""), "");
  EXPECT_EQ(NormalizeProgramName("alacritty\nadditional=foo"), "");
  EXPECT_EQ(NormalizeProgramName("alacritty\r"), "");
  EXPECT_EQ(NormalizeProgramName("/usr/bin/\nalacritty"), "");
}

TEST(PreeditWindowConfigTest, DefaultTargetPrograms) {
  // Terminal emulators (24)
  constexpr absl::string_view kTerminals[] = {
      "gnome-terminal", "gnome-terminal-server", "kgx",
      "ptyxis",         "alacritty",             "wezterm",
      "wezterm-gui",    "ghostty",               "kitty",
      "foot",           "footclient",            "konsole",
      "tilix",          "terminator",            "xterm",
      "urxvt",          "rxvt-unicode",          "st",
      "rio",            "warp-terminal",         "tabby",
      "hyper",          "xfce4-terminal",        "mate-terminal",
  };
  for (absl::string_view terminal : kTerminals) {
    EXPECT_TRUE(IsDefaultPreeditWindowTargetProgram(terminal)) << terminal;
  }

  // IDEs / editors with integrated terminals (17)
  constexpr absl::string_view kIdes[] = {
      "code",     "code-insiders", "cursor",     "windsurf", "antigravity",
      "studio",   "studio.sh",     "zed",        "zed-editor", "idea",
      "idea.sh",  "pycharm",       "pycharm.sh", "clion",    "clion.sh",
      "goland",   "goland.sh",
  };
  for (absl::string_view ide : kIdes) {
    EXPECT_TRUE(IsDefaultPreeditWindowTargetProgram(ide)) << ide;
  }

  // Mixed-case and full-path variants
  EXPECT_TRUE(IsDefaultPreeditWindowTargetProgram("GNOME-Terminal-Server"));
  EXPECT_TRUE(IsDefaultPreeditWindowTargetProgram("/usr/bin/Alacritty"));
  EXPECT_TRUE(
      IsDefaultPreeditWindowTargetProgram("/opt/android-studio/bin/Studio.SH"));

  // Non-default apps
  EXPECT_FALSE(IsDefaultPreeditWindowTargetProgram(""));
  EXPECT_FALSE(IsDefaultPreeditWindowTargetProgram("firefox"));
  EXPECT_FALSE(IsDefaultPreeditWindowTargetProgram("google-chrome"));
  EXPECT_FALSE(IsDefaultPreeditWindowTargetProgram("gedit"));
  EXPECT_FALSE(IsDefaultPreeditWindowTargetProgram("gnome-text-editor"));
  EXPECT_FALSE(IsDefaultPreeditWindowTargetProgram("nautilus"));
  EXPECT_FALSE(IsDefaultPreeditWindowTargetProgram("libreoffice"));
}

TEST(PreeditWindowConfigTest, ShouldShowPrecedence) {
  // Intentionally include unnormalized (mixed-case / full-path) entries.
  const ProgramNameSet additional = {"/usr/local/bin/CustomTerm", "BothApp"};
  const ProgramNameSet excluded = {"/usr/bin/Alacritty", "bothapp"};

  // kOff always hides.
  EXPECT_FALSE(ShouldShowPreeditWindow("ptyxis", PreeditWindowMode::kOff,
                                       additional, excluded));
  EXPECT_FALSE(ShouldShowPreeditWindow("customterm", PreeditWindowMode::kOff,
                                       additional, excluded));

  // kAlways always shows (even for non-default, excluded, or empty).
  EXPECT_TRUE(ShouldShowPreeditWindow("firefox", PreeditWindowMode::kAlways,
                                      additional, excluded));
  EXPECT_TRUE(ShouldShowPreeditWindow("alacritty", PreeditWindowMode::kAlways,
                                      additional, excluded));
  EXPECT_TRUE(ShouldShowPreeditWindow("", PreeditWindowMode::kAlways,
                                      additional, excluded));

  // kAuto: excluded takes precedence over additional and built-in defaults.
  EXPECT_FALSE(ShouldShowPreeditWindow("ALACRITTY", PreeditWindowMode::kAuto,
                                       additional, excluded));
  EXPECT_FALSE(ShouldShowPreeditWindow("BOTHAPP", PreeditWindowMode::kAuto,
                                       additional, excluded));
  EXPECT_TRUE(ShouldShowPreeditWindow("customterm", PreeditWindowMode::kAuto,
                                      additional, excluded));
  EXPECT_TRUE(ShouldShowPreeditWindow("/opt/bin/CustomTerm",
                                      PreeditWindowMode::kAuto, additional,
                                      excluded));
  EXPECT_TRUE(ShouldShowPreeditWindow("ghostty", PreeditWindowMode::kAuto,
                                      additional, excluded));
  EXPECT_FALSE(ShouldShowPreeditWindow("firefox", PreeditWindowMode::kAuto,
                                       additional, excluded));
  EXPECT_FALSE(ShouldShowPreeditWindow("", PreeditWindowMode::kAuto, additional,
                                       excluded));

  // Overload taking PreeditWindowConfigData.
  PreeditWindowConfigData config;
  config.mode = PreeditWindowMode::kAuto;
  config.additional_programs = additional;
  config.excluded_programs = excluded;
  EXPECT_FALSE(ShouldShowPreeditWindow("alacritty", config));
  EXPECT_TRUE(ShouldShowPreeditWindow("customterm", config));
  EXPECT_TRUE(ShouldShowPreeditWindow("kitty", config));
  EXPECT_FALSE(ShouldShowPreeditWindow("firefox", config));
}

TEST(PreeditWindowConfigTest, ParseAndSerializeConfig) {
  const std::string raw =
      "\xEF\xBB\xBF"
      "# Comment line\r\n"
      "; Another comment\r\n"
      "\r\n"
      "invalid line without equals\r\n"
      "unknown_key=ignored\r\n"
      "mode = off\r\n"
      "MODE = always\r\n"
      "additional = /usr/local/bin/MyTerm\r\n"
      "additional = myterm\r\n"
      "additional =   \r\n"
      "excluded = GNOME-Terminal-Server\r\n"
      "excluded = /usr/bin/Alacritty\r\n"
      "excluded =\r\n";

  const PreeditWindowConfigData parsed = ParsePreeditWindowConfig(raw);
  EXPECT_EQ(parsed.mode, PreeditWindowMode::kAlways);
  EXPECT_EQ(parsed.additional_programs, ProgramNameSet({"myterm"}));
  EXPECT_EQ(parsed.excluded_programs,
            ProgramNameSet({"alacritty", "gnome-terminal-server"}));

  const std::string serialized = SerializePreeditWindowConfig(parsed);
  EXPECT_EQ(serialized,
            "mode=always\n"
            "additional=myterm\n"
            "excluded=alacritty\n"
            "excluded=gnome-terminal-server\n");
  EXPECT_EQ(ParsePreeditWindowConfig(serialized), parsed);

  // Serialization normalizes, deduplicates, and sorts unnormalized inputs.
  PreeditWindowConfigData unnormalized;
  unnormalized.mode = PreeditWindowMode::kAuto;
  unnormalized.additional_programs = {"/opt/ZTerm", "aterm", "ATERM", ""};
  unnormalized.excluded_programs = {"/usr/bin/Kitty", "foot"};
  EXPECT_EQ(SerializePreeditWindowConfig(unnormalized),
            "mode=auto\n"
            "additional=aterm\n"
            "additional=zterm\n"
            "excluded=foot\n"
            "excluded=kitty\n");
}

TEST(PreeditWindowConfigTest, InMemoryStoragePersistenceAndToggle) {
  InMemoryPreeditWindowConfigStorage storage;
  PreeditWindowConfig config(&storage);

  // Default mode is kAuto when storage is empty.
  EXPECT_EQ(config.LoadMode(), PreeditWindowMode::kAuto);
  EXPECT_TRUE(config.ShouldShowForProgram("Ptyxis"));
  EXPECT_TRUE(config.ShouldShowForProgram("/usr/bin/alacritty"));
  EXPECT_FALSE(config.ShouldShowForProgram("firefox"));

  // Switch to kAlways and kOff.
  EXPECT_TRUE(config.SaveMode(PreeditWindowMode::kAlways));
  EXPECT_EQ(config.LoadMode(), PreeditWindowMode::kAlways);
  EXPECT_TRUE(config.ShouldShowForProgram("firefox"));

  EXPECT_TRUE(config.SaveMode(PreeditWindowMode::kOff));
  EXPECT_EQ(config.LoadMode(), PreeditWindowMode::kOff);
  EXPECT_FALSE(config.ShouldShowForProgram("ptyxis"));

  // Back to kAuto and toggle a default app off then back on.
  EXPECT_TRUE(config.SaveMode(PreeditWindowMode::kAuto));
  EXPECT_TRUE(config.ToggleProgramInAutoMode("Ptyxis"));
  EXPECT_FALSE(config.IsProgramEnabledInAutoMode("ptyxis"));
  EXPECT_FALSE(config.ShouldShowForProgram("/usr/bin/PTYXIS"));
  EXPECT_EQ(config.LoadExcludedPrograms().count("ptyxis"), 1);
  EXPECT_EQ(config.LoadAdditionalPrograms().count("ptyxis"), 0);

  EXPECT_TRUE(config.ToggleProgramInAutoMode("/usr/bin/ptyxis"));
  EXPECT_TRUE(config.IsProgramEnabledInAutoMode("ptyxis"));
  EXPECT_TRUE(config.ShouldShowForProgram("ptyxis"));
  EXPECT_EQ(config.LoadExcludedPrograms().count("ptyxis"), 0);
  EXPECT_EQ(config.LoadAdditionalPrograms().count("ptyxis"), 0);

  // Toggle a non-default app on then back off.
  EXPECT_TRUE(config.ToggleProgramInAutoMode("/usr/local/bin/MyTerm"));
  EXPECT_TRUE(config.IsProgramEnabledInAutoMode("myterm"));
  EXPECT_TRUE(config.ShouldShowForProgram("MyTerm"));
  EXPECT_EQ(config.LoadAdditionalPrograms().count("myterm"), 1);
  EXPECT_EQ(config.LoadExcludedPrograms().count("myterm"), 0);

  // Verify persistence across separate PreeditWindowConfig instances.
  PreeditWindowConfig another_view(&storage);
  EXPECT_TRUE(another_view.ShouldShowForProgram("myterm"));

  EXPECT_TRUE(config.ToggleProgramInAutoMode("MYTERM"));
  EXPECT_FALSE(config.IsProgramEnabledInAutoMode("myterm"));
  EXPECT_FALSE(config.ShouldShowForProgram("myterm"));
  EXPECT_EQ(config.LoadAdditionalPrograms().count("myterm"), 0);
  EXPECT_EQ(config.LoadExcludedPrograms().count("myterm"), 0);

  // Empty, whitespace-only, trailing-slash, and newline inputs cannot toggle.
  EXPECT_FALSE(config.ToggleProgramInAutoMode(""));
  EXPECT_FALSE(config.ToggleProgramInAutoMode("   "));
  EXPECT_FALSE(config.ToggleProgramInAutoMode("/usr/bin/"));
  EXPECT_FALSE(config.ToggleProgramInAutoMode("myterm\n"));

  // Simulate write failure: state must remain unchanged.
  storage.set_allow_write(false);
  EXPECT_FALSE(config.SaveMode(PreeditWindowMode::kAlways));
  EXPECT_FALSE(config.ToggleProgramInAutoMode("firefox"));
  EXPECT_EQ(config.LoadMode(), PreeditWindowMode::kAuto);
  EXPECT_FALSE(config.IsProgramEnabledInAutoMode("firefox"));
}

class PreeditWindowConfigFileTest : public testing::TestWithTempUserProfile {};

TEST_F(PreeditWindowConfigFileTest, FileStorageRoundTripUnderUserProfile) {
  FilePreeditWindowConfigStorage storage;
  const std::string resolved_path = storage.ResolvePath();
  ASSERT_FALSE(resolved_path.empty());

  PreeditWindowConfig config(&storage);
  EXPECT_EQ(config.LoadMode(), PreeditWindowMode::kAuto);
  EXPECT_TRUE(config.ShouldShowForProgram("alacritty"));
  EXPECT_FALSE(config.ShouldShowForProgram("firefox"));

  EXPECT_TRUE(config.ToggleProgramInAutoMode("Alacritty"));
  EXPECT_TRUE(config.ToggleProgramInAutoMode("CustomShell"));
  EXPECT_TRUE(config.SaveMode(PreeditWindowMode::kAuto));

  EXPECT_TRUE(FileUtil::FileExists(resolved_path).ok());
  EXPECT_EQ(CountTempFilesInDirectory(FileUtil::Dirname(resolved_path)), 0);

  // Default-constructed PreeditWindowConfig reads the same user profile file.
  PreeditWindowConfig reloaded;
  EXPECT_EQ(reloaded.LoadMode(), PreeditWindowMode::kAuto);
  EXPECT_FALSE(reloaded.ShouldShowForProgram("alacritty"));
  EXPECT_TRUE(reloaded.ShouldShowForProgram("customshell"));
  EXPECT_EQ(reloaded.LoadExcludedPrograms(), ProgramNameSet({"alacritty"}));
  EXPECT_EQ(reloaded.LoadAdditionalPrograms(), ProgramNameSet({"customshell"}));
}

TEST_F(PreeditWindowConfigFileTest,
       FileStorageCustomPathCreatesNestedDirectories) {
  TempDirectory temp_dir = testing::MakeTempDirectoryOrDie();
  const std::string nested_path =
      FileUtil::JoinPath({temp_dir.path(), "nested", "dir",
                          "preedit_window_config.txt"});

  // Plain filesystem path creates missing parent directories recursively.
  FilePreeditWindowConfigStorage plain_storage(nested_path);
  EXPECT_EQ(plain_storage.ResolvePath(), nested_path);
  EXPECT_EQ(plain_storage.Read(), std::nullopt);
  EXPECT_TRUE(plain_storage.Write("mode=always\nadditional=customterm\n"));
  EXPECT_TRUE(FileUtil::FileExists(nested_path).ok());
  EXPECT_EQ(CountTempFilesInDirectory(FileUtil::Dirname(nested_path)), 0);

  // file:// prefix resolves directly to the same path and reads back content.
  FilePreeditWindowConfigStorage file_uri_storage(
      absl::StrCat("file://", nested_path));
  EXPECT_EQ(file_uri_storage.ResolvePath(), nested_path);
  const std::optional<std::string> content = file_uri_storage.Read();
  ASSERT_TRUE(content.has_value());
  EXPECT_EQ(*content, "mode=always\nadditional=customterm\n");

  // Unsupported prefixes and empty filenames fail safely.
  for (absl::string_view unsupported :
       {"", "system://preedit_window_config.txt",
        "memory://preedit_window_config.txt", "file://"}) {
    FilePreeditWindowConfigStorage invalid_storage(unsupported);
    EXPECT_EQ(invalid_storage.ResolvePath(), "") << unsupported;
    EXPECT_EQ(invalid_storage.Read(), std::nullopt) << unsupported;
    EXPECT_FALSE(invalid_storage.Write("mode=auto\n")) << unsupported;
  }
}

TEST_F(PreeditWindowConfigFileTest, FileStorageAtomicOverwrite) {
  TempDirectory temp_dir = testing::MakeTempDirectoryOrDie();
  const std::string config_path =
      FileUtil::JoinPath(temp_dir.path(), "preedit_window_config.txt");

  FilePreeditWindowConfigStorage storage(config_path);
  PreeditWindowConfig config(&storage);

  EXPECT_TRUE(config.SaveMode(PreeditWindowMode::kAlways));
  EXPECT_TRUE(config.ToggleProgramInAutoMode("custom1"));
  EXPECT_TRUE(config.ToggleProgramInAutoMode("custom2"));
  EXPECT_TRUE(config.SaveMode(PreeditWindowMode::kOff));
  EXPECT_TRUE(config.ToggleProgramInAutoMode("alacritty"));
  EXPECT_TRUE(config.SaveMode(PreeditWindowMode::kAuto));

  const std::optional<std::string> raw = storage.Read();
  ASSERT_TRUE(raw.has_value());
  EXPECT_EQ(*raw,
            "mode=auto\n"
            "additional=custom1\n"
            "additional=custom2\n"
            "excluded=alacritty\n");
  EXPECT_EQ(CountTempFilesInDirectory(temp_dir.path()), 0);
}

}  // namespace
}  // namespace mozc::unix_base
