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
    // 手前の物の外側では、隣り合う画素の移った先の間隔をこの倍率までに抑える。
    float maxStretch = 2.0f;
    // 移ってくる画素は x から direction 側の gain 以内にある。その奥行きを持ち上げる手前の物は、
    // さらに gain / (maxStretch - 1) 以内にある。
    int reach = int(ceil(gain * (1.0f + 1.0f / (maxStretch - 1.0f)))) + 1;

    // 隣り合う画素の移った先の間は面としてつなぐ。手前の物の陰から見える部分には映像がないので、
    // 手前の物に近い背景ほど奥行きを持ち上げ、背景をなだらかに引き伸ばして覆う。
    // 遠い側から x へ向かって調べ、同じ位置に複数が移るときは最後に見つかる手前の面を選ぶ。
    float sourceX = x;
    float nextLanding = 0.0f; // x から direction 側へ測った、移った先の位置
    for (int i = reach; i >= 0; i--) {
        float d = float(depth.sample(linearClamp, float2((x + direction * float(i)) / width, v)).r);
        float landing = float(i) + gain * (d - 1.0f);
        if (i < reach) {
            landing = max(landing, nextLanding - maxStretch);
        }
        if (landing <= 0.0f && nextLanding > 0.0f) {
            sourceX = x + direction * (float(i) - landing / (nextLanding - landing));
        }
        nextLanding = landing;
    }
    output.write(input.sample(linearClamp, float2(sourceX / width, v)), position);
}

kernel void stereo3DPresent(
    texture2d<half, access::sample> stereo [[texture(0)]],
    texture2d<half, access::write> drawable [[texture(1)]],
    constant float &eyeShift [[buffer(0)]],
    constant float &zoom [[buffer(1)]],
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
    float scale = max(regionSize.x / eyeSize.x, regionSize.y / eyeSize.y) * zoom;
    float eye = float(position.x) < regionSize.x ? 0.0f : 1.0f;
    float2 local = float2(float(position.x) - eye * regionSize.x, float(position.y)) + 0.5f;
    // 半分の領域の中心はゴーグルのレンズの中心より外側にあるため、左目は右へ、右目は左へ
    // 片目幅の eyeShift の割合ずつ寄せて、遠くの物を両目で重ねられる位置に置く。
    local.x -= (1.0f - 2.0f * eye) * eyeShift * regionSize.x;
    float2 eyeUV = (local - regionSize * 0.5f) / (eyeSize * scale) + 0.5f;
    if (any(eyeUV < 0.0f) || any(eyeUV > 1.0f)) {
        drawable.write(half4(0.0h, 0.0h, 0.0h, 1.0h), position);
        return;
    }
    // 左右の映像が中央の境界で混ざらないようにする。
    float halfTexel = 0.5f / eyeSize.x;
    eyeUV.x = clamp(eyeUV.x, halfTexel, 1.0f - halfTexel);
    float2 uv = float2((eye + eyeUV.x) * 0.5f, eyeUV.y);
    drawable.write(half4(stereo.sample(linearClamp, uv).rgb, 1.0h), position);
}
