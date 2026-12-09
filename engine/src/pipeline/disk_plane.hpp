// disk_plane.hpp -- bounded CPU I/O over full-resolution float32 planes.
//
// A plane is a scratch file, not a full MTLBuffer or a memory mapping. Pixels
// live in fixed-size disk tiles so complete-row and complete-column slabs both
// have bounded, sequential tile I/O. Copies share the file; the last owner
// closes it. The file is unlinked as soon as it has been opened.
#pragma once

#include <cstddef>
#include <cstdint>
#include <functional>
#include <memory>
#include <string>

namespace spk {

class DiskPlane {
public:
    using CancelCheck = std::function<bool()>;
    uint32_t w = 0, h = 0, c = 0;

    /// No RAM/sparse-file fallback: creation reserves disk blocks first.
    /// `out` is left unchanged on failure. directory empty uses the app's
    /// Darwin user temp directory; an explicit path is useful for job stores
    /// and error tests. Tile edge is 256 by default, supported range 1...512.
    static bool create(uint32_t width, uint32_t height, uint32_t channels,
                       DiskPlane& out, std::string& error, uint32_t tile_edge = 256,
                       const std::string& directory = {});

    bool valid() const;
    size_t bytes() const;           ///< logical tightly packed pixel bytes
    size_t storage_bytes() const;   ///< padded tile storage reserved on disk
    uint32_t tile_edge() const;

    /// row_stride_floats is the caller's pitch, in float values (not bytes).
    /// Only the requested rectangle is read/written; destination/source row
    /// padding is untouched. The scratch allocation is at most one disk tile.
    /// Cancellation is checked before each tile and returns "render cancelled".
    bool read_rect(uint32_t x, uint32_t y, uint32_t width, uint32_t height,
                   float* destination, size_t row_stride_floats,
                   std::string& error, const CancelCheck& cancelled = {}) const;
    bool write_rect(uint32_t x, uint32_t y, uint32_t width, uint32_t height,
                    const float* source, size_t row_stride_floats,
                    std::string& error, const CancelCheck& cancelled = {});
    bool read_rows(uint32_t y, uint32_t rows, float* destination,
                   std::string& error, const CancelCheck& cancelled = {}) const;
    bool write_rows(uint32_t y, uint32_t rows, const float* source,
                    std::string& error, const CancelCheck& cancelled = {});

private:
    struct State;
    std::shared_ptr<State> state_;
    bool transfer(bool writing, uint32_t x, uint32_t y, uint32_t width, uint32_t height,
                  void* pixels, size_t stride, std::string& error,
                  const CancelCheck& cancelled) const;
};

} // namespace spk
