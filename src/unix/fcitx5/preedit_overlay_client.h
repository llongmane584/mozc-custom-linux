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

#ifndef MOZC_UNIX_FCITX5_PREEDIT_OVERLAY_CLIENT_H_
#define MOZC_UNIX_FCITX5_PREEDIT_OVERLAY_CLIENT_H_

#include <fcitx-utils/dbus/bus.h>
#include <fcitx-utils/dbus/servicewatcher.h>

#include <cstdint>
#include <functional>
#include <memory>

#include "unix/fcitx5/preedit_window_util.h"

namespace fcitx {

inline constexpr char kPreeditOverlayDBusService[] =
    "org.mozc.CustomLinux.PreeditOverlay";
inline constexpr char kPreeditOverlayDBusPath[] =
    "/org/mozc/CustomLinux/PreeditOverlay";
inline constexpr char kPreeditOverlayDBusInterface[] =
    "org.mozc.CustomLinux.PreeditOverlay";

// Non-blocking D-Bus client that streams structured floating preedit and
// candidate state to the companion GNOME Shell extension
// (mozc-floating-preedit@mozc-custom-linux) when available. Falls back
// gracefully (isAvailable() == false) on desktops where the extension is not
// running.
class PreeditOverlayClient {
 public:
  using CandidateSelectedCallback = std::function<void(int32_t)>;

  explicit PreeditOverlayClient(
      dbus::Bus* bus, CandidateSelectedCallback on_candidate_selected = {});
  ~PreeditOverlayClient();

  PreeditOverlayClient(const PreeditOverlayClient&) = delete;
  PreeditOverlayClient& operator=(const PreeditOverlayClient&) = delete;

  bool isAvailable() const { return available_; }

  void Update(const PreeditOverlayState& state);
  void Hide();

 private:
  dbus::Bus* bus_ = nullptr;
  CandidateSelectedCallback on_candidate_selected_;
  std::unique_ptr<dbus::ServiceWatcher> watcher_;
  std::unique_ptr<dbus::ServiceWatcherEntry> watch_entry_;
  std::unique_ptr<dbus::Slot> signal_slot_;
  bool available_ = false;
  bool visible_ = false;
};

}  // namespace fcitx

#endif  // MOZC_UNIX_FCITX5_PREEDIT_OVERLAY_CLIENT_H_
