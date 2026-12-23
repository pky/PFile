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
    // 元の画素は x + direction * gain * (d - 1) へ移す。一番手前（d = 1）は動かさず、奥ほど左目は左、
    // 右目は右へ移して、全体を画面の奥に置く（非交差視差）。左右の差は最大で片目幅の 6%。
    float direction = position.x < eyeWidth ? 1.0f : -1.0f;
    float gain = 0.03f * width;
    int radius = int(ceil(gain)) + 1;

    // 移ってくる画素は x から direction 側にしかないので、その側だけを探す。
    // 奥行きは移す前の画素で読む。同じ位置に複数が移るときは手前を選ぶ。
    float hitDepth = -1.0f;
    float sourceX = x;
    float minDepth = 2.0f;
    float previousDepth = float(depth.sample(linearClamp, float2((x - direction * 2.0f) / width, v)).r);
    float d = float(depth.sample(linearClamp, float2((x - direction) / width, v)).r);
    for (int i = -1; i <= radius; i++) {
        float candidate = x + direction * float(i);
        float nextDepth = float(depth.sample(linearClamp, float2((candidate + direction) / width, v)).r);
        minDepth = min(minDepth, d);
        float landing = candidate + direction * gain * (d - 1.0f);
        // 奥行きの境目の途中にある画素は、両隣との間に穴ができて、背景の中に筋として孤立する。
        // そうした画素は移す元に使わず、背景で埋める。
        bool isolated = gain * (d - previousDepth) > 1.0f && gain * (nextDepth - d) > 1.0f;
        if (!isolated && abs(landing - x) <= 0.5f && d > hitDepth) {
            hitDepth = d;
            sourceX = x - direction * gain * (d - 1.0f);
        }
        previousDepth = d;
        d = nextDepth;
    }
    // どの画素も移ってこない位置（手前の物の陰から見える部分）は、近くの奥の画素で埋める。
    if (hitDepth < 0.0f) {
        float nearest = INFINITY;
        for (int i = -1; i <= radius; i++) {
            float candidate = x + direction * float(i);
            float d = float(depth.sample(linearClamp, float2(candidate / width, v)).r);
            if (d > minDepth + 0.05f) {
                continue;
            }
            float error = abs(candidate + direction * gain * (d - 1.0f) - x);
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
    constant float &eyeShift [[buffer(0)]],
    uint2 position [[thread_position_in_grid]]
) {
    float2 size = float2(drawable.get_width(), drawable.get_height());
    if (any(float2(position) >= size)) {
        return;
    }
    float2 stereoSize = float2(stereo.get_width(), stereo.get_height());
    // 画面の左半分に左目、右半分に右目を、それぞれの領域を埋めるように拡大して中央を切り抜く。
    float2 regionSize = float2(size.x * 0.5f, size.y);
    float2 eyeSize = float2(stereoSize.x * 0.5f, stereoSize.y);
    float scale = max(regionSize.x / eyeSize.x, regionSize.y / eyeSize.y);
    float eye = float(position.x) < regionSize.x ? 0.0f : 1.0f;
    float2 local = float2(float(position.x) - eye * regionSize.x, float(position.y)) + 0.5f;
    // 半分の領域の中心はゴーグルのレンズの中心より外側にあるため、左目は右へ、右目は左へ
    // 片目幅の eyeShift の割合ずつ寄せて、遠くの物を両目で重ねられる位置に置く。
    local.x -= (1.0f - 2.0f * eye) * eyeShift * regionSize.x;
    float2 eyeUV = (local - regionSize * 0.5f) / (eyeSize * scale) + 0.5f;
    // 左右の映像が中央の境界で混ざらないようにする。
    float halfTexel = 0.5f / eyeSize.x;
    eyeUV.x = clamp(eyeUV.x, halfTexel, 1.0f - halfTexel);
    float2 uv = float2((eye + eyeUV.x) * 0.5f, eyeUV.y);
    drawable.write(half4(stereo.sample(linearClamp, uv).rgb, 1.0h), position);
}
