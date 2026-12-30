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

#ifndef MOZC_CONFIG_BOUNDARY_SYMBOL_CONFIG_H_
#define MOZC_CONFIG_BOUNDARY_SYMBOL_CONFIG_H_

#include <cstddef>
#include <memory>
#include <string>
#include <utility>

#include "absl/base/thread_annotations.h"
#include "absl/container/flat_hash_set.h"
#include "absl/strings/string_view.h"
#include "absl/synchronization/mutex.h"
#include "base/file_util.h"

namespace mozc::config {

// Immutable set of Unicode code points treated as neutral boundary symbols
// (such as brackets and punctuation) during user history learning and lookup.
class BoundarySymbolSet {
 public:
  struct SplitResult {
    absl::string_view leading;
    absl::string_view core;
    absl::string_view trailing;
  };

  BoundarySymbolSet() = default;
  explicit BoundarySymbolSet(absl::flat_hash_set<char32_t> symbols)
      : symbols_(std::move(symbols)) {}

  // Returns the built-in default set of boundary symbols.
  static BoundarySymbolSet Default();

  // Parses a user configuration text into a BoundarySymbolSet.
  //
  // Format:
  //   - Blank lines and lines whose first non-whitespace character is '#' are
  //     ignored as comments.
  //   - On non-comment lines, ASCII spaces and tabs are ignored as separators,
  //     and every other Unicode code point is added to the set.
  //   - Escape sequences:
  //       \#  -> '#'
  //       \\  -> '\'
  //       \s  -> ' ' (ASCII space)
  static BoundarySymbolSet Parse(absl::string_view content);

  bool empty() const { return symbols_.empty(); }
  size_t size() const { return symbols_.size(); }

  bool IsBoundarySymbolChar(char32_t cp) const {
    return symbols_.contains(cp);
  }

  // Returns true iff `text` is non-empty and every code point in `text` is a
  // configured boundary symbol.
  bool IsBoundarySymbolOnly(absl::string_view text) const;

  // Splits `text` into leading boundary symbols, non-symbol core, and trailing
  // boundary symbols. If `text` consists only of boundary symbols, `core` and
  // `trailing` are empty and `leading` equals `text`.
  SplitResult SplitBoundarySymbols(absl::string_view text) const;

  // Returns `text` with leading and trailing boundary symbols stripped.
  absl::string_view StripBoundarySymbols(absl::string_view text) const {
    return SplitBoundarySymbols(text).core;
  }

 private:
  absl::flat_hash_set<char32_t> symbols_;
};

// Loads and caches BoundarySymbolSet from the user's Mozc profile directory:
//   user://ignore_boundary_symbols.txt
//
// Platform paths:
//   - macOS:   ~/Library/Application Support/Mozc/ignore_boundary_symbols.txt
//   - Linux:   ~/.config/mozc/ignore_boundary_symbols.txt
//   - Windows: %LOCALAPPDATA%\Mozc\ignore_boundary_symbols.txt (user profile)
//
// If the file does not exist, falls back to BoundarySymbolSet::Default().
// If the file exists, it is automatically reloaded whenever its modification
// time or resolved path changes, so edits take effect without rebuilding or
// restarting Mozc. An existing empty/comment-only file disables boundary
// symbol normalization.
class BoundarySymbolConfig {
 public:
  static constexpr absl::string_view kConfigFileName =
      "user://ignore_boundary_symbols.txt";

  BoundarySymbolConfig();

  // Returns a thread-safe snapshot of the currently active symbol set,
  // reloading from disk if the user config file was added, edited, or removed.
  std::shared_ptr<const BoundarySymbolSet> GetSnapshot() const;

  // Forces a reload from disk (or resets to defaults if the file is absent).
  void Reload() const;

  // Process-wide singleton used by conversion/prediction history components.
  static BoundarySymbolConfig* GetDefault();

 private:
  void ReloadLocked(const std::string& filename, bool file_exists,
                    FileTimeStamp mtime) const
      ABSL_EXCLUSIVE_LOCKS_REQUIRED(mutex_);

  mutable absl::Mutex mutex_;
  mutable std::string last_filename_ ABSL_GUARDED_BY(mutex_);
  mutable bool has_file_ ABSL_GUARDED_BY(mutex_) = false;
  mutable FileTimeStamp last_mtime_ ABSL_GUARDED_BY(mutex_) = 0;
  mutable std::shared_ptr<const BoundarySymbolSet> current_
      ABSL_GUARDED_BY(mutex_);
};

}  // namespace mozc::config

#endif  // MOZC_CONFIG_BOUNDARY_SYMBOL_CONFIG_H_
