// Ending a platform view without waiting for its worker thread.
//
// The shell calls dispose on its platform thread. A worker blocked in the
// V4L2 driver (a hanging STK1160 takes 9-14 s per ioctl) must not hold that
// thread, or the whole interface stops taking input. What the shell needs
// after dispose is only that no ihs_pv_submit runs any more (platform_view.h);
// SubmitGate gives that, DisposeInBackground does the rest (join, free) off the
// platform thread.
#pragma once

#include <memory>
#include <mutex>
#include <thread>
#include <utility>

namespace vg {

// Runs a submit only while open. Close() waits for a submit that is running
// and keeps every later one out.
class SubmitGate {
 public:
  // Calls fn() and returns true if the gate is open, otherwise false.
  template <class Fn>
  bool Run(Fn&& fn) {
    const std::scoped_lock lock(mutex_);
    if (closed_) {
      return false;
    }
    std::forward<Fn>(fn)();
    return true;
  }

  void Close() {
    const std::scoped_lock lock(mutex_);
    closed_ = true;
  }

  [[nodiscard]] bool closed() {
    const std::scoped_lock lock(mutex_);
    return closed_;
  }

 private:
  std::mutex mutex_;
  bool closed_ = false;
};

// Destroys @object on a thread of its own, which returns at once; the
// destructor may wait (join a worker blocked in a driver, free buffers).
template <class T>
void DisposeInBackground(std::unique_ptr<T> object) {
  std::thread([owned = std::move(object)]() mutable {
    owned.reset();
  }).detach();
}

}  // namespace vg
