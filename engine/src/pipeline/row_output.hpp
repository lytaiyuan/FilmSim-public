#pragma once

#include <algorithm>
#include <cstddef>
#include <cstdint>
#include <limits>
#include <string>

#include "spektrafilm/spk_engine.h"

namespace spk::row_output {

constexpr uint32_t kDefaultRows = 256;
constexpr uint32_t kMaximumRows = 1024;

struct Plan {
    uint32_t width = 0, height = 0, stride = 0, rows = 0;
};

inline spk_status make_plan(uint32_t width, uint32_t height, uint32_t alignment,
                            uint32_t requested_rows, spk_rows_callback callback,
                            Plan& out, std::string& error) {
    if (!callback || requested_rows > kMaximumRows || !width || !height || !alignment) {
        error = "row output needs a callback, a nonempty image and requested_rows in 0...1024";
        return SPK_ERR_INVALID_ARG;
    }
    const uint64_t stride = (uint64_t(width) + alignment - 1) / alignment * alignment;
    const uint32_t rows = std::min(height, requested_rows ? requested_rows : kDefaultRows);
    if (stride > std::numeric_limits<uint32_t>::max() ||
        uint64_t(width) * rows > std::numeric_limits<uint32_t>::max() ||
        stride * rows > std::numeric_limits<uint32_t>::max() ||
        stride * rows > std::numeric_limits<size_t>::max() / (4 * sizeof(uint16_t))) {
        error = "row output dimensions overflow the conversion buffer";
        return SPK_ERR_RESOURCE;
    }
    out = {width, height, uint32_t(stride), rows};
    return SPK_OK;
}

// The same delivery loop is exercised without a GPU. Fill supplies a completed
// borrowed band; it must keep its backing storage alive through the callback.
template<class Fill>
spk_status deliver(const Plan& plan, spk_rows_callback callback, void* context,
                    Fill&& fill, std::string& error) {
    for (uint32_t y = 0; y < plan.height;) {
        spk_row_span span{nullptr, plan.width, plan.height, y,
                          std::min(plan.rows, plan.height - y), plan.stride};
        const spk_status status = fill(span, error);
        if (status != SPK_OK) return status;
        if (!span.rgba16) {
            error = "row output conversion returned no pixels";
            return SPK_ERR_INTERNAL;
        }
        if (callback(context, &span) != 0) {
            error = "render cancelled";
            return SPK_ERR_CANCELLED;
        }
        y += span.rows;
    }
    return SPK_OK;
}

}  // namespace spk::row_output
