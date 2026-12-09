#include <metal_stdlib>
using namespace metal;

// The input is the actual displayed encoded-sRGB RGBA8Unorm image. Luma is
// encoded-domain Rec.709, not linear-light luminance or a RAW sensor histogram.
kernel void mobileHistogram(texture2d<float, access::read> image [[texture(0)]],
                            device atomic_uint *bins [[buffer(0)]],
                            constant uint2 &grid [[buffer(1)]],
                            uint2 position [[thread_position_in_grid]]) {
    if (position.x >= grid.x || position.y >= grid.y) return;
    // Sample global, stratified pixel centers over the complete texture.
    // Integer arithmetic keeps tail/portrait/very narrow grids deterministic.
    uint x = uint((ulong(position.x) * 2ul + 1ul) * ulong(image.get_width()) / (ulong(grid.x) * 2ul));
    uint y = uint((ulong(position.y) * 2ul + 1ul) * ulong(image.get_height()) / (ulong(grid.y) * 2ul));
    float3 rgb = saturate(image.read(uint2(x, y)).rgb);
    uint3 colour = min(uint3(round(rgb * 255.0f)), uint3(255u));
    uint luma = min(uint(round(dot(rgb, float3(0.2126f, 0.7152f, 0.0722f)) * 255.0f)), 255u);
    atomic_fetch_add_explicit(&bins[colour.r], 1u, memory_order_relaxed);
    atomic_fetch_add_explicit(&bins[256u + colour.g], 1u, memory_order_relaxed);
    atomic_fetch_add_explicit(&bins[512u + colour.b], 1u, memory_order_relaxed);
    atomic_fetch_add_explicit(&bins[768u + luma], 1u, memory_order_relaxed);
}
