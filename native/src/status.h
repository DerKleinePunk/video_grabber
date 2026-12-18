// What the view needs to know about the source, derived from what the
// capture reports. A separate class so the transitions are testable without
// a device.

#pragma once

#include <cstdint>

#include "v4l2_capture.h"

namespace vg {

// Values as GrabberStatus in lib/src/grabber_source.dart (same order).
enum class Status : int32_t {
  kConnecting = 0,
  kPlaying = 1,
  kNoSignal = 2,
  kDeviceMissing = 3,
  kError = 4,
};

class StatusTracker {
 public:
  // If no frame arrives for this long, the signal counts as lost.
  explicit StatusTracker(uint64_t no_signal_after_ms = 1000)
      : no_signal_after_ms_(no_signal_after_ms) {}

  void OnOpen(OpenResult result, uint64_t now_ms);

  // A buffer came back from the driver, or the wait ended. A frame alone
  // does not mean playing: it may still be dropped (incomplete, broken JPEG,
  // failed conversion or submit). Only OnShown() does.
  void OnWait(WaitResult result, uint64_t now_ms);

  // A frame went to the screen (or was complete while the view is
  // suspended, so it would have).
  void OnShown(uint64_t now_ms);

  [[nodiscard]] Status status() const { return status_; }
  [[nodiscard]] uint64_t frames() const { return frames_; }

 private:
  uint64_t no_signal_after_ms_;
  Status status_ = Status::kConnecting;
  uint64_t last_frame_ms_ = 0;
  uint64_t opened_ms_ = 0;
  uint64_t frames_ = 0;

  void CheckNoSignal(uint64_t now_ms);
};

// What vg_status() reports for a @stored status whose last shown frame was
// at @last_shown_ms. A playing status is only true while frames are shown:
// if the worker is stuck in the driver it cannot publish the loss itself, so
// the reader downgrades a stale "playing" to no signal.
Status EffectiveStatus(Status stored, uint64_t last_shown_ms, uint64_t now_ms,
                       uint64_t no_signal_after_ms);

}  // namespace vg
