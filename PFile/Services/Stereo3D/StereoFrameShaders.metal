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
    float width = float(eyeWidth);
    float x = float(position.x % eyeWidth) + 0.5f;
    float v = (float(position.y) + 0.5f) / float(output.get_height());
    // 元の画素は x + direction * gain * (d - 0.5) へ移す。左目は手前ほど右、右目は手前ほど左（交差視差）。
    float direction = position.x < eyeWidth ? 1.0f : -1.0f;
    float gain = 0.015f * width;
    int radius = int(ceil(gain * 0.5f)) + 1;

    // 奥行きは移す前の画素で読む。同じ位置に複数が移るときは手前を選ぶ。
    float hitDepth = -1.0f;
    float sourceX = x;
    float minDepth = 2.0f;
    for (int i = -radius; i <= radius; i++) {
        float candidate = x + float(i);
        float d = float(depth.sample(linearClamp, float2(candidate / width, v)).r);
        minDepth = min(minDepth, d);
        float landing = candidate + direction * gain * (d - 0.5f);
        if (abs(landing - x) <= 0.5f && d > hitDepth) {
            hitDepth = d;
            sourceX = x - direction * gain * (d - 0.5f);
        }
    }
    // どの画素も移ってこない位置（手前の物の陰から見える部分）は、近くの奥の画素で埋める。
    if (hitDepth < 0.0f) {
        float nearest = INFINITY;
        for (int i = -radius; i <= radius; i++) {
            float candidate = x + float(i);
            float d = float(depth.sample(linearClamp, float2(candidate / width, v)).r);
            if (d > minDepth + 0.05f) {
                continue;
            }
            float error = abs(candidate + direction * gain * (d - 0.5f) - x);
            if (error < nearest) {
                nearest = error;
                sourceX = candidate;
            }
        }
    }
    output.write(input.sample(linearClamp, float2(sourceX / width, v)), position);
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
