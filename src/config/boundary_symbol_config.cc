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

#include "config/boundary_symbol_config.h"

#include <cstddef>
#include <memory>
#include <string>
#include <utility>

#include "absl/base/no_destructor.h"
#include "absl/container/flat_hash_set.h"
#include "absl/log/log.h"
#include "absl/status/status.h"
#include "absl/status/statusor.h"
#include "absl/strings/str_split.h"
#include "absl/strings/string_view.h"
#include "absl/synchronization/mutex.h"
#include "base/config_file_stream.h"
#include "base/file_util.h"
#include "base/strings/unicode.h"

namespace mozc::config {
namespace {

// Built-in default symbols treated as neutral boundaries during history
// learning and lookup. Users can override this entire set at runtime by
// creating `ignore_boundary_symbols.txt` in their Mozc user profile directory.
constexpr absl::string_view kDefaultBoundarySymbols =
    "「」『』（）()［］[]｛｝{}【】〈〉《》〔〕〝〟"
    "\"'“”‘’"
    "、。，．,.！？!?：；:;・／/…‥";

absl::string_view TrimAsciiHorizontalSpace(absl::string_view s) {
  while (!s.empty() && (s.front() == ' ' || s.front() == '\t')) {
    s.remove_prefix(1);
  }
  while (!s.empty() &&
         (s.back() == ' ' || s.back() == '\t' || s.back() == '\r')) {
    s.remove_suffix(1);
  }
  return s;
}

}  // namespace

// static
BoundarySymbolSet BoundarySymbolSet::Default() {
  return Parse(kDefaultBoundarySymbols);
}

// static
BoundarySymbolSet BoundarySymbolSet::Parse(absl::string_view content) {
  absl::flat_hash_set<char32_t> symbols;
  for (absl::string_view raw_line : absl::StrSplit(content, '\n')) {
    if (!raw_line.empty() && raw_line.back() == '\r') {
      raw_line.remove_suffix(1);
    }
    const absl::string_view trimmed = TrimAsciiHorizontalSpace(raw_line);
    if (trimmed.empty() || trimmed.front() == '#') {
      continue;
    }

    const Utf8AsChars32 chars(raw_line);
    for (auto it = chars.begin(); it != chars.end(); ++it) {
      const char32_t cp = it.char32();
      if (cp == U' ' || cp == U'\t') {
        continue;
      }
      if (cp == U'\\') {
        auto next = it;
        ++next;
        if (next != chars.end()) {
          const char32_t escaped = next.char32();
          if (escaped == U'#' || escaped == U'\\') {
            symbols.insert(escaped);
            it = next;
            continue;
          }
          if (escaped == U's' || escaped == U' ') {
            symbols.insert(U' ');
            it = next;
            continue;
          }
        }
      }
      symbols.insert(cp);
    }
  }
  return BoundarySymbolSet(std::move(symbols));
}

bool BoundarySymbolSet::IsBoundarySymbolOnly(absl::string_view text) const {
  if (text.empty() || symbols_.empty()) {
    return false;
  }
  for (const char32_t cp : Utf8AsChars32(text)) {
    if (!symbols_.contains(cp)) {
      return false;
    }
  }
  return true;
}

BoundarySymbolSet::SplitResult BoundarySymbolSet::SplitBoundarySymbols(
    absl::string_view text) const {
  if (text.empty() || symbols_.empty()) {
    return {absl::string_view(), text, absl::string_view()};
  }

  const Utf8AsChars32 chars(text);
  auto it = chars.begin();
  while (it != chars.end() && symbols_.contains(it.char32())) {
    ++it;
  }

  if (it == chars.end()) {
    return {text, absl::string_view(), absl::string_view()};
  }

  const size_t leading_bytes =
      static_cast<size_t>(it.to_address() - text.data());
  size_t core_end_bytes = leading_bytes;
  for (auto cur = it; cur != chars.end(); ++cur) {
    if (!symbols_.contains(cur.char32())) {
      core_end_bytes =
          static_cast<size_t>(cur.to_address() - text.data()) + cur.size();
    }
  }

  return {text.substr(0, leading_bytes),
          text.substr(leading_bytes, core_end_bytes - leading_bytes),
          text.substr(core_end_bytes)};
}

BoundarySymbolConfig::BoundarySymbolConfig()
    : current_(std::make_shared<const BoundarySymbolSet>(
          BoundarySymbolSet::Default())) {}

std::shared_ptr<const BoundarySymbolSet> BoundarySymbolConfig::GetSnapshot()
    const {
  const std::string filename = ConfigFileStream::GetFileName(kConfigFileName);
  const absl::StatusOr<FileTimeStamp> mtime_or =
      FileUtil::GetModificationTime(filename);
  const bool file_exists = mtime_or.ok();
  const FileTimeStamp mtime = file_exists ? *mtime_or : 0;

  absl::MutexLock lock(mutex_);
  if (filename != last_filename_ || file_exists != has_file_ ||
      (file_exists && mtime != last_mtime_)) {
    ReloadLocked(filename, file_exists, mtime);
  }
  return current_;
}

void BoundarySymbolConfig::Reload() const {
  const std::string filename = ConfigFileStream::GetFileName(kConfigFileName);
  const absl::StatusOr<FileTimeStamp> mtime_or =
      FileUtil::GetModificationTime(filename);
  const bool file_exists = mtime_or.ok();
  const FileTimeStamp mtime = file_exists ? *mtime_or : 0;

  absl::MutexLock lock(mutex_);
  ReloadLocked(filename, file_exists, mtime);
}

void BoundarySymbolConfig::ReloadLocked(const std::string& filename,
                                        bool file_exists,
                                        FileTimeStamp mtime) const {
  last_filename_ = filename;
  has_file_ = file_exists;
  last_mtime_ = mtime;

  if (!file_exists) {
    current_ =
        std::make_shared<const BoundarySymbolSet>(BoundarySymbolSet::Default());
    return;
  }

  const absl::StatusOr<std::string> contents = FileUtil::GetContents(filename);
  if (!contents.ok()) {
    LOG(WARNING) << "Failed to read boundary symbol config " << filename << ": "
                 << contents.status();
    current_ =
        std::make_shared<const BoundarySymbolSet>(BoundarySymbolSet::Default());
    return;
  }

  current_ = std::make_shared<const BoundarySymbolSet>(
      BoundarySymbolSet::Parse(*contents));
}

// static
BoundarySymbolConfig* BoundarySymbolConfig::GetDefault() {
  static absl::NoDestructor<BoundarySymbolConfig> instance;
  return instance.get();
}

}  // namespace mozc::config
