#pragma once

#include <atomic>

namespace spk {

// Progress is a value snapshot and is reset with `Progress{}` on each render.
// std::atomic itself is not copyable, so preserve that value behavior while
// making only the independently written cancellation bit thread-safe. This
// flag publishes no other data; relaxed loads/stores are sufficient.
class CancellationFlag {
public:
    CancellationFlag(bool value = false) noexcept : value_(value) {}
    CancellationFlag(const CancellationFlag& other) noexcept : value_(other.load()) {}
    CancellationFlag& operator=(const CancellationFlag& other) noexcept {
        store(other.load());
        return *this;
    }
    CancellationFlag& operator=(bool value) noexcept { store(value); return *this; }
    operator bool() const noexcept { return load(); }
    bool load() const noexcept { return value_.load(std::memory_order_relaxed); }
    void store(bool value) noexcept { value_.store(value, std::memory_order_relaxed); }

private:
    std::atomic<bool> value_;
};

}  // namespace spk
