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

#include "unix/fcitx5/preedit_overlay_client.h"

#include <fcitx-utils/dbus/bus.h>
#include <fcitx-utils/dbus/matchrule.h>
#include <fcitx-utils/dbus/message.h>
#include <fcitx-utils/dbus/servicewatcher.h>

#include <cstdint>
#include <memory>
#include <string>
#include <utility>
#include <vector>

#include "unix/fcitx5/preedit_window_util.h"

namespace fcitx {

PreeditOverlayClient::PreeditOverlayClient(
    dbus::Bus* bus, CandidateSelectedCallback on_candidate_selected)
    : bus_(bus), on_candidate_selected_(std::move(on_candidate_selected)) {
  if (bus_ == nullptr || !bus_->isOpen()) {
    return;
  }
  watcher_ = std::make_unique<dbus::ServiceWatcher>(*bus_);
  watch_entry_ = watcher_->watchService(
      kPreeditOverlayDBusService,
      [this](const std::string& /*name*/, const std::string& /*old_owner*/,
             const std::string& new_owner) {
        available_ = !new_owner.empty();
        if (!available_) {
          visible_ = false;
        }
      });

  if (on_candidate_selected_) {
    dbus::MatchRule rule(kPreeditOverlayDBusService, kPreeditOverlayDBusPath,
                         kPreeditOverlayDBusInterface, "CandidateSelected");
    signal_slot_ = bus_->addMatch(rule, [this](dbus::Message& msg) {
      int32_t id = -1;
      msg >> id;
      if (on_candidate_selected_) {
        on_candidate_selected_(id);
      }
      return true;
    });
  }
}

PreeditOverlayClient::~PreeditOverlayClient() { Hide(); }

void PreeditOverlayClient::Update(const PreeditOverlayState& state) {
  if (!available_ || bus_ == nullptr || !bus_->isOpen()) {
    return;
  }
  if (state.segments.empty()) {
    Hide();
    return;
  }

  dbus::Message msg = bus_->createMethodCall(kPreeditOverlayDBusService,
                                             kPreeditOverlayDBusPath,
                                             kPreeditOverlayDBusInterface,
                                             "UpdateOverlay");
  if (!msg) {
    return;
  }

  std::vector<dbus::DBusStruct<std::string, int32_t>> wire_segments;
  wire_segments.reserve(state.segments.size());
  for (const auto& seg : state.segments) {
    wire_segments.emplace_back(seg.text, seg.annotation);
  }

  std::vector<dbus::DBusStruct<int32_t, std::string, std::string, std::string>>
      wire_candidates;
  wire_candidates.reserve(state.candidates.size());
  for (const auto& cand : state.candidates) {
    wire_candidates.emplace_back(cand.id, cand.label, cand.value, cand.comment);
  }

  msg << wire_segments << state.cursor_char << wire_candidates
      << state.focused_candidate_index << state.aux_text << state.rect_x
      << state.rect_y << state.rect_w << state.rect_h << state.relative
      << state.scale;
  if (msg.send()) {
    visible_ = true;
  }
}

void PreeditOverlayClient::Hide() {
  if (!visible_) {
    return;
  }
  visible_ = false;
  if (!available_ || bus_ == nullptr || !bus_->isOpen()) {
    return;
  }
  dbus::Message msg = bus_->createMethodCall(kPreeditOverlayDBusService,
                                             kPreeditOverlayDBusPath,
                                             kPreeditOverlayDBusInterface,
                                             "HidePreedit");
  if (msg) {
    msg.send();
  }
}

}  // namespace fcitx
