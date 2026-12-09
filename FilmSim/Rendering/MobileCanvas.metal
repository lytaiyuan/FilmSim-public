#include <metal_stdlib>
using namespace metal;
struct MobileCanvasVertex { float4 position [[position]]; float2 uv; };
// Image placement is independent of the drawable viewport, which stays at
// screen size. A finite quad preserves letterboxing while clip-space handles
// magnified content outside the screen without oversized Metal viewports.
vertex MobileCanvasVertex mobileCanvasVertex(uint id [[vertex_id]],
                                             constant float4 &placement [[buffer(0)]]) {
    float2 p = float2((id & 1u) == 0u ? -1.0f : 1.0f,
                      (id & 2u) == 0u ? -1.0f : 1.0f);
    return {float4(p * placement.xy + placement.zw, 0, 1), float2((p.x+1)*0.5, (1-p.y)*0.5)};
}
fragment float4 mobileCanvasFragment(MobileCanvasVertex in [[stage_in]], texture2d<float> image [[texture(0)]]) {
    constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
    return float4(image.sample(s,in.uv).rgb,1);
}
