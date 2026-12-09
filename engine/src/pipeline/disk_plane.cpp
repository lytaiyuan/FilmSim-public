#include "disk_plane.hpp"

#if defined(_WIN32)

// The first low-memory export executor is Apple/POSIX-only. Vulkan does not
// enable that execution mode, but the shared pipeline must still link on
// Windows. No POSIX header or allocation fallback enters a Windows build.
namespace spk {
struct DiskPlane::State {};
namespace {
bool unsupported_disk_plane(std::string& error) {
    error = "disk-backed export planes are not supported by this platform";
    return false;
}
}
bool DiskPlane::create(uint32_t, uint32_t, uint32_t, DiskPlane&, std::string& error,
                       uint32_t, const std::string&) { return unsupported_disk_plane(error); }
bool DiskPlane::valid() const { return false; }
size_t DiskPlane::bytes() const { return 0; }
size_t DiskPlane::storage_bytes() const { return 0; }
uint32_t DiskPlane::tile_edge() const { return 0; }
bool DiskPlane::read_rect(uint32_t, uint32_t, uint32_t, uint32_t, float*, size_t,
                          std::string& error, const CancelCheck&) const { return unsupported_disk_plane(error); }
bool DiskPlane::write_rect(uint32_t, uint32_t, uint32_t, uint32_t, const float*, size_t,
                           std::string& error, const CancelCheck&) { return unsupported_disk_plane(error); }
bool DiskPlane::read_rows(uint32_t, uint32_t, float*, std::string& error,
                          const CancelCheck&) const { return unsupported_disk_plane(error); }
bool DiskPlane::write_rows(uint32_t, uint32_t, const float*, std::string& error,
                           const CancelCheck&) { return unsupported_disk_plane(error); }
bool DiskPlane::transfer(bool, uint32_t, uint32_t, uint32_t, uint32_t, void*, size_t,
                         std::string& error, const CancelCheck&) const { return unsupported_disk_plane(error); }
} // namespace spk

#else

#include <algorithm>
#include <cerrno>
#include <climits>
#include <cstdlib>
#include <cstring>
#include <fcntl.h>
#include <limits>
#include <mutex>
#include <new>
#include <sys/stat.h>
#include <sys/types.h>
#include <unistd.h>
#include <vector>

namespace spk {
namespace {

bool multiply(size_t a, size_t b, size_t& out) {
    if (b && a > std::numeric_limits<size_t>::max() / b) return false;
    out = a * b;
    return true;
}

std::string default_directory() {
    if (const char* configured = std::getenv("SPEKTRAFILM_PLANE_DIR"); configured && *configured)
        return configured;
#ifdef __APPLE__
    char path[PATH_MAX];
    const size_t length = confstr(_CS_DARWIN_USER_TEMP_DIR, path, sizeof path);
    if (length && length <= sizeof path) return path;
#endif
    const char* temporary = std::getenv("TMPDIR");
    return temporary && *temporary ? temporary : "/tmp";
}

bool io_all(int fd, bool writing, void* data, size_t count, size_t offset, std::string& error) {
    auto* bytes = static_cast<unsigned char*>(data);
    size_t transferred = 0;
    while (transferred < count) {
        // POSIX limits a single transfer to SSIZE_MAX. Tile I/O is normally
        // under 16 MiB, but keep this helper correct independently of that.
        const size_t piece = std::min(count - transferred, size_t(SSIZE_MAX));
        const ssize_t result = writing
            ? pwrite(fd, bytes + transferred, piece, off_t(offset + transferred))
            : pread(fd, bytes + transferred, piece, off_t(offset + transferred));
        if (result < 0 && errno == EINTR) continue;
        if (result <= 0) {
            error = result == 0 ? "disk plane: unexpected end of scratch file"
                               : std::string("disk plane ") + (writing ? "write: " : "read: ") + std::strerror(errno);
            return false;
        }
        transferred += size_t(result);
    }
    return true;
}

bool reserve_file(int fd, size_t bytes, std::string& error) {
#ifdef __APPLE__
    fstore_t allocation{};
    allocation.fst_flags = F_ALLOCATEALL;
    allocation.fst_posmode = F_PEOFPOSMODE;
    allocation.fst_length = off_t(bytes);
    int result;
    do { result = fcntl(fd, F_PREALLOCATE, &allocation); } while (result < 0 && errno == EINTR);
    if (result < 0) {
        error = "disk plane reserve: " + std::string(std::strerror(errno));
        return false;
    }
#else
    int result;
    do { result = posix_fallocate(fd, 0, off_t(bytes)); } while (result == EINTR);
    if (result) {
        error = "disk plane reserve: " + std::string(std::strerror(result));
        return false;
    }
#endif
    int resized;
    do { resized = ftruncate(fd, off_t(bytes)); } while (resized < 0 && errno == EINTR);
    if (resized < 0) {
        error = "disk plane resize: " + std::string(std::strerror(errno));
        return false;
    }
    return true;
}

} // namespace

struct DiskPlane::State {
    int descriptor = -1;
    uint32_t width = 0, height = 0, channels = 0, edge = 0;
    size_t logical_bytes = 0, reserved_bytes = 0, tiles_x = 0, tile_bytes = 0;
    mutable std::mutex io_lock;
    ~State() { if (descriptor >= 0) close(descriptor); }
};

bool DiskPlane::create(uint32_t width, uint32_t height, uint32_t channels,
                       DiskPlane& out, std::string& error, uint32_t edge,
                       const std::string& directory) {
    if (!width || !height || !channels || channels > 16 || !edge || edge > 512) {
        error = "disk plane: nonempty dimensions, 1...16 channels and tile edge 1...512 required";
        return false;
    }
    size_t pixels, elements, logical, tile_elements, tile_bytes, tile_count, reserved;
    const size_t tiles_x = (size_t(width) + edge - 1) / edge;
    const size_t tiles_y = (size_t(height) + edge - 1) / edge;
    if (!multiply(width, height, pixels) || !multiply(pixels, channels, elements) ||
        !multiply(elements, sizeof(float), logical) || !multiply(size_t(edge) * edge, channels, tile_elements) ||
        !multiply(tile_elements, sizeof(float), tile_bytes) || !multiply(tiles_x, tiles_y, tile_count) ||
        !multiply(tile_count, tile_bytes, reserved) || reserved > size_t(std::numeric_limits<off_t>::max())) {
        error = "disk plane: dimensions overflow scratch-file addressing";
        return false;
    }
    try {
        auto state = std::make_shared<State>();
        std::string path = (directory.empty() ? default_directory() : directory) + "/filmsim-plane-XXXXXX";
        state->descriptor = mkstemp(path.data());
        if (state->descriptor < 0) {
            error = "disk plane create: " + std::string(std::strerror(errno));
            return false;
        }
        // The descriptor owns the scratch inode. Cancellation, exceptions and
        // process exit cannot leave a multi-gigabyte named temporary file.
        if (unlink(path.c_str()) != 0) {
            const int failure = errno;
            close(state->descriptor); state->descriptor = -1;
            (void)unlink(path.c_str());
            error = "disk plane unlink: " + std::string(std::strerror(failure));
            return false;
        }
        (void)fcntl(state->descriptor, F_SETFD, FD_CLOEXEC);
        if (!reserve_file(state->descriptor, reserved, error)) return false;
        state->width = width; state->height = height; state->channels = channels;
        state->edge = edge; state->tiles_x = tiles_x; state->tile_bytes = tile_bytes;
        state->logical_bytes = logical; state->reserved_bytes = reserved;
        DiskPlane made;
        made.w = width; made.h = height; made.c = channels; made.state_ = std::move(state);
        out = std::move(made);
        return true;
    } catch (const std::bad_alloc&) {
        error = "disk plane: not enough memory for scratch metadata";
        return false;
    }
}

bool DiskPlane::valid() const {
    return state_ && state_->descriptor >= 0 && w == state_->width && h == state_->height && c == state_->channels;
}
size_t DiskPlane::bytes() const { return valid() ? state_->logical_bytes : 0; }
size_t DiskPlane::storage_bytes() const { return valid() ? state_->reserved_bytes : 0; }
uint32_t DiskPlane::tile_edge() const { return valid() ? state_->edge : 0; }

bool DiskPlane::read_rect(uint32_t x, uint32_t y, uint32_t width, uint32_t height,
                          float* destination, size_t stride, std::string& error,
                          const CancelCheck& cancelled) const {
    return transfer(false, x, y, width, height, destination, stride, error, cancelled);
}
bool DiskPlane::write_rect(uint32_t x, uint32_t y, uint32_t width, uint32_t height,
                           const float* source, size_t stride, std::string& error,
                           const CancelCheck& cancelled) {
    return transfer(true, x, y, width, height, const_cast<float*>(source), stride, error, cancelled);
}
bool DiskPlane::read_rows(uint32_t y, uint32_t rows, float* destination,
                          std::string& error, const CancelCheck& cancelled) const {
    return read_rect(0, y, w, rows, destination, size_t(w) * c, error, cancelled);
}
bool DiskPlane::write_rows(uint32_t y, uint32_t rows, const float* source,
                           std::string& error, const CancelCheck& cancelled) {
    return write_rect(0, y, w, rows, source, size_t(w) * c, error, cancelled);
}

bool DiskPlane::transfer(bool writing, uint32_t x, uint32_t y, uint32_t width, uint32_t height,
                         void* pixels, size_t stride, std::string& error,
                         const CancelCheck& cancelled) const {
    size_t stride_bytes, addressable;
    if (!valid() || !pixels || !width || !height || uint64_t(x) + width > w || uint64_t(y) + height > h ||
        stride < size_t(width) * c || !multiply(stride, sizeof(float), stride_bytes) ||
        !multiply(size_t(height - 1), stride_bytes, addressable) ||
        addressable > std::numeric_limits<size_t>::max() - size_t(width) * c * sizeof(float)) {
        error = "disk plane: invalid rectangle or row stride";
        return false;
    }
    if (cancelled && cancelled()) { error = "render cancelled"; return false; }
    try {
        // Serialize RMW against other views of the same plane. In particular,
        // adjacent 128-row slabs share a 256-row storage tile.
        std::lock_guard<std::mutex> lock(state_->io_lock);
        std::vector<float> tile(state_->tile_bytes / sizeof(float));
        auto* image = static_cast<unsigned char*>(pixels);
        const uint32_t edge = state_->edge;
        const uint32_t first_tx = x / edge, last_tx = (x + width - 1) / edge;
        const uint32_t first_ty = y / edge, last_ty = (y + height - 1) / edge;
        const size_t pixel_bytes = size_t(c) * sizeof(float);
        for (uint32_t ty = first_ty; ty <= last_ty; ++ty) {
            for (uint32_t tx = first_tx; tx <= last_tx; ++tx) {
                if (cancelled && cancelled()) { error = "render cancelled"; return false; }
                const size_t tile_offset = (size_t(ty) * state_->tiles_x + tx) * state_->tile_bytes;
                const uint32_t tile_x = tx * edge, tile_y = ty * edge;
                const uint32_t left = std::max(x, tile_x), top = std::max(y, tile_y);
                const uint32_t right = uint32_t(std::min(uint64_t(x) + width, uint64_t(tile_x) + edge));
                const uint32_t bottom = uint32_t(std::min(uint64_t(y) + height, uint64_t(tile_y) + edge));
                // Full tile writes do not need its old bytes. Edge tiles and
                // partial bands preserve all logical pixels outside the rect.
                const bool full_tile = left == tile_x && top == tile_y && right - left == edge && bottom - top == edge;
                if (!writing || !full_tile) {
                    if (!io_all(state_->descriptor, false, tile.data(), state_->tile_bytes, tile_offset, error)) return false;
                }
                for (uint32_t row = top; row < bottom; ++row) {
                    unsigned char* caller = image + size_t(row - y) * stride_bytes + size_t(left - x) * pixel_bytes;
                    float* stored = tile.data() + (size_t(row - tile_y) * edge + left - tile_x) * c;
                    if (writing) std::memcpy(stored, caller, size_t(right - left) * pixel_bytes);
                    else std::memcpy(caller, stored, size_t(right - left) * pixel_bytes);
                }
                if (writing && !io_all(state_->descriptor, true, tile.data(), state_->tile_bytes, tile_offset, error)) return false;
            }
        }
        return true;
    } catch (const std::bad_alloc&) {
        error = "disk plane: not enough memory for one tile";
        return false;
    }
}

} // namespace spk

#endif // _WIN32
