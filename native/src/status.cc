#include "status.h"

namespace vg {

void StatusTracker::OnOpen(OpenResult result, uint64_t now_ms) {
  switch (result) {
    case OpenResult::kOk:
      status_ = Status::kConnecting;
      opened_ms_ = now_ms;
      last_frame_ms_ = 0;
      break;
    case OpenResult::kMissing:
      status_ = Status::kDeviceMissing;
      break;
    case OpenResult::kError:
      status_ = Status::kError;
      break;
  }
}

void StatusTracker::OnWait(WaitResult result, uint64_t now_ms) {
  switch (result) {
    case WaitResult::kFrame:
    case WaitResult::kTimeout:
      CheckNoSignal(now_ms);
      break;
    case WaitResult::kGone:
      status_ = Status::kDeviceMissing;
      break;
    case WaitResult::kError:
      status_ = Status::kError;
      break;
  }
}

void StatusTracker::OnShown(uint64_t now_ms) {
  status_ = Status::kPlaying;
  last_frame_ms_ = now_ms;
  ++frames_;
}

void StatusTracker::CheckNoSignal(uint64_t now_ms) {
  const uint64_t since = last_frame_ms_ != 0 ? last_frame_ms_ : opened_ms_;
  if (now_ms >= since && now_ms - since >= no_signal_after_ms_) {
    status_ = Status::kNoSignal;
  }
}

Status EffectiveStatus(Status stored, uint64_t last_shown_ms, uint64_t now_ms,
                       uint64_t no_signal_after_ms) {
  if (stored == Status::kPlaying && now_ms > last_shown_ms &&
      now_ms - last_shown_ms >= no_signal_after_ms) {
    return Status::kNoSignal;
  }
  return stored;
}

}  // namespace vg
