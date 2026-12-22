#include <metal_stdlib>
using namespace metal;

constexpr sampler linearClamp(coord::normalized, address::clamp_to_edge, filter::linear);

kernel void stereo3DOrient(
    texture2d<half, access::sample> input [[texture(0)]],
    texture2d<half, access::write> output [[texture(1)]],
    constant float4 &sourceX [[buffer(0)]],
    constant float4 &sourceY [[buffer(1)]],
    uint2 position [[thread_position_in_grid]]
) {
    if (position.x >= output.get_width() || position.y >= output.get_height()) {
        return;
    }
    float2 uv = (float2(position) + 0.5f) / float2(output.get_width(), output.get_height());
    float3 point = float3(uv, 1.0f);
    float2 sourceUV = float2(dot(sourceX.xyz, point), dot(sourceY.xyz, point));
    output.write(input.sample(linearClamp, sourceUV), position);
}

kernel void stereo3DSynthesize(
    texture2d<half, access::sample> input [[texture(0)]],
    texture2d<half, access::sample> depth [[texture(1)]],
    texture2d<half, access::write> output [[texture(2)]],
    uint2 position [[thread_position_in_grid]]
) {
    if (position.x >= output.get_width() || position.y >= output.get_height()) {
        return;
    }
    uint eyeWidth = output.get_width() / 2;
    float2 uv = (float2(position.x % eyeWidth, position.y) + 0.5f) / float2(eyeWidth, output.get_height());
    float d = float(depth.sample(linearClamp, uv).r);
    float shift = (0.015f * float(eyeWidth)) * (d - 0.5f);
    uv.x += (position.x < eyeWidth ? -shift : shift) / float(eyeWidth);
    output.write(input.sample(linearClamp, uv), position);
}

kernel void stereo3DPresent(
    texture2d<half, access::sample> stereo [[texture(0)]],
    texture2d<half, access::write> drawable [[texture(1)]],
    uint2 position [[thread_position_in_grid]]
) {
    float2 size = float2(drawable.get_width(), drawable.get_height());
    if (any(float2(position) >= size)) {
        return;
    }
    float2 stereoSize = float2(stereo.get_width(), stereo.get_height());
    float scale = min(size.x / stereoSize.x, size.y / stereoSize.y);
    float2 fittedSize = stereoSize * scale;
    float2 uv = (float2(position) + 0.5f - (size - fittedSize) * 0.5f) / fittedSize;
    if (any(uv < 0.0f) || any(uv >= 1.0f)) {
        drawable.write(half4(0.0h, 0.0h, 0.0h, 1.0h), position);
        return;
    }
    // 縮小時に左右の映像が中央の境界で混ざらないようにする。
    float eye = uv.x < 0.5f ? 0.0f : 0.5f;
    float halfTexel = 0.5f / stereoSize.x;
    uv.x = clamp(uv.x, eye + halfTexel, eye + 0.5f - halfTexel);
    drawable.write(half4(stereo.sample(linearClamp, uv).rgb, 1.0h), position);
}
