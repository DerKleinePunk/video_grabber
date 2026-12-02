#include "../src/view_lifetime.h"

#include <atomic>
#include <chrono>
#include <memory>
#include <thread>

#include "check.h"

using Clock = std::chrono::steady_clock;

namespace {

long long MsSince(Clock::time_point t) {
  return std::chrono::duration_cast<std::chrono::milliseconds>(Clock::now() - t)
      .count();
}

// Stands in for GrabberView: a worker that is stuck in the "driver" for
// @blocked_ms, then tries to submit once; the destructor joins it.
class StuckView {
 public:
  StuckView(int blocked_ms, std::atomic<int>* submits,
            std::atomic<bool>* destroyed)
      : submits_(submits), destroyed_(destroyed) {
    worker_ = std::thread([this, blocked_ms] {
      std::this_thread::sleep_for(std::chrono::milliseconds(blocked_ms));
      gate_.Run([this] { ++*submits_; });
    });
  }
  StuckView(const StuckView&) = delete;
  StuckView& operator=(const StuckView&) = delete;
  StuckView(StuckView&&) = delete;
  StuckView& operator=(StuckView&&) = delete;
  ~StuckView() {
    worker_.join();
    destroyed_->store(true);
  }
  void Close() { gate_.Close(); }

 private:
  vg::SubmitGate gate_;
  std::atomic<int>* submits_;
  std::atomic<bool>* destroyed_;
  std::thread worker_;
};

}  // namespace

TEST_CASE(an_open_gate_runs_the_submit) {
  vg::SubmitGate gate;
  int runs = 0;
  EXPECT(gate.Run([&] { ++runs; }));
  EXPECT(runs == 1);
  EXPECT(!gate.closed());
}

TEST_CASE(a_closed_gate_keeps_every_submit_out) {
  vg::SubmitGate gate;
  gate.Close();
  int runs = 0;
  EXPECT(!gate.Run([&] { ++runs; }));
  EXPECT(runs == 0);
  EXPECT(gate.closed());
}

// The shell's rule: after dispose returns no submit may still be running.
TEST_CASE(close_waits_for_a_submit_that_is_running) {
  vg::SubmitGate gate;
  std::atomic<bool> inside{false};
  std::atomic<bool> finished{false};
  std::thread worker([&] {
    gate.Run([&] {
      inside.store(true);
      std::this_thread::sleep_for(std::chrono::milliseconds(200));
      finished.store(true);
    });
  });
  while (!inside.load()) {
    std::this_thread::yield();
  }
  gate.Close();
  EXPECT(finished.load());
  worker.join();
}

// The bug of 2026-12-02 on jeep-pi: dispose waited 9-14 s for a worker stuck
// in the STK1160 driver, and the interface took no input meanwhile.
TEST_CASE(dispose_returns_at_once_while_the_worker_is_stuck) {
  std::atomic<int> submits{0};
  std::atomic<bool> destroyed{false};
  auto view = std::make_unique<StuckView>(1500, &submits, &destroyed);
  const auto start = Clock::now();
  view->Close();
  vg::DisposeInBackground(std::move(view));
  EXPECT(MsSince(start) < 100);
  EXPECT(!destroyed.load());
  // The worker comes out of the driver later: no submit, then it is freed.
  const auto wait = Clock::now();
  while (!destroyed.load() && MsSince(wait) < 5000) {
    std::this_thread::sleep_for(std::chrono::milliseconds(10));
  }
  EXPECT(destroyed.load());
  EXPECT(submits.load() == 0);
}

int main() { return check::RunAll(); }
