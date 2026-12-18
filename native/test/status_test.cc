#include "../src/status.h"

#include "check.h"

using vg::OpenResult;
using vg::Status;
using vg::WaitResult;

TEST_CASE(after_open_it_is_connecting) {
  vg::StatusTracker t;
  EXPECT(t.status() == Status::kConnecting);
  t.OnOpen(OpenResult::kOk, 100);
  EXPECT(t.status() == Status::kConnecting);
}

TEST_CASE(without_frames_no_signal_only_after_the_timeout) {
  vg::StatusTracker t(1000);
  t.OnOpen(OpenResult::kOk, 100);
  t.OnWait(WaitResult::kTimeout, 600);
  EXPECT(t.status() == Status::kConnecting);
  t.OnWait(WaitResult::kTimeout, 1100);
  EXPECT(t.status() == Status::kNoSignal);
}

TEST_CASE(shown_frame_means_playing_and_signal_loss_is_detected) {
  vg::StatusTracker t(1000);
  t.OnOpen(OpenResult::kOk, 0);
  t.OnWait(WaitResult::kFrame, 50);
  t.OnShown(50);
  EXPECT(t.status() == Status::kPlaying);
  t.OnWait(WaitResult::kTimeout, 900);
  EXPECT(t.status() == Status::kPlaying);
  t.OnWait(WaitResult::kTimeout, 1050);
  EXPECT(t.status() == Status::kNoSignal);
  t.OnWait(WaitResult::kFrame, 1100);
  t.OnShown(1100);
  EXPECT(t.status() == Status::kPlaying);
  EXPECT(t.frames() == 2);
}

// #3: frames that arrive but never reach the screen (incomplete, broken
// JPEG, failed conversion or submit) must not count as a live picture.
TEST_CASE(frames_that_are_never_shown_end_in_no_signal) {
  vg::StatusTracker t(1000);
  t.OnOpen(OpenResult::kOk, 0);
  t.OnWait(WaitResult::kFrame, 40);
  EXPECT(t.status() == Status::kConnecting);
  t.OnShown(40);
  EXPECT(t.status() == Status::kPlaying);
  for (uint64_t ms = 80; ms <= 1000; ms += 40) {
    t.OnWait(WaitResult::kFrame, ms);  // dropped, not shown
  }
  EXPECT(t.status() == Status::kPlaying);
  t.OnWait(WaitResult::kFrame, 1080);
  EXPECT(t.status() == Status::kNoSignal);
  EXPECT(t.frames() == 1);
}

// #4: vg_status() must not trust a playing status whose last shown frame is
// old: the worker may be stuck in the driver and never publish again.
TEST_CASE(a_stale_playing_status_reads_as_no_signal) {
  EXPECT(vg::EffectiveStatus(Status::kPlaying, 1000, 1500, 1000) ==
         Status::kPlaying);
  EXPECT(vg::EffectiveStatus(Status::kPlaying, 1000, 2000, 1000) ==
         Status::kNoSignal);
  EXPECT(vg::EffectiveStatus(Status::kPlaying, 1000, 60000, 1000) ==
         Status::kNoSignal);
  // Only playing is downgraded; the others say themselves what is wrong.
  EXPECT(vg::EffectiveStatus(Status::kError, 0, 60000, 1000) == Status::kError);
  EXPECT(vg::EffectiveStatus(Status::kConnecting, 0, 60000, 1000) ==
         Status::kConnecting);
  // A clock that went backwards (or a frame stamped later) is not stale.
  EXPECT(vg::EffectiveStatus(Status::kPlaying, 5000, 4000, 1000) ==
         Status::kPlaying);
}

TEST_CASE(missing_or_unplugged_device) {
  vg::StatusTracker t;
  t.OnOpen(OpenResult::kMissing, 0);
  EXPECT(t.status() == Status::kDeviceMissing);
  t.OnOpen(OpenResult::kOk, 10);
  t.OnWait(WaitResult::kFrame, 20);
  t.OnShown(20);
  t.OnWait(WaitResult::kGone, 30);
  EXPECT(t.status() == Status::kDeviceMissing);
}

TEST_CASE(error_stays_until_the_next_open) {
  vg::StatusTracker t;
  t.OnOpen(OpenResult::kError, 0);
  EXPECT(t.status() == Status::kError);
  t.OnOpen(OpenResult::kOk, 5);
  EXPECT(t.status() == Status::kConnecting);
  t.OnWait(WaitResult::kError, 6);
  EXPECT(t.status() == Status::kError);
}

TEST_CASE(values_match_the_dart_side) {
  EXPECT(static_cast<int>(Status::kConnecting) == 0);
  EXPECT(static_cast<int>(Status::kPlaying) == 1);
  EXPECT(static_cast<int>(Status::kNoSignal) == 2);
  EXPECT(static_cast<int>(Status::kDeviceMissing) == 3);
  EXPECT(static_cast<int>(Status::kError) == 4);
}

int main() { return check::RunAll(); }
