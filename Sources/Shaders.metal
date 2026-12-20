#include <metal_stdlib>
using namespace metal;

// One quad per glyph or solid rect; positions and uv are in pixels.
struct Inst { float2 pos; float2 size; float2 uv; uint color; uint pad; };

struct VOut {
    float4 position [[position]];
    float2 uv;
    float4 color [[flat]];
    uint kind [[flat]];   // 1: a glyph with colours of its own, read from the second atlas
};

vertex VOut vs(uint vid [[vertex_id]], uint iid [[instance_id]],
               const device Inst *inst [[buffer(0)]],
               constant float2 &viewport [[buffer(1)]]) {
    Inst i = inst[iid];
    float2 c = float2(vid & 1, vid >> 1);
    float2 p = i.pos + c * i.size;
    VOut o;
    o.position = float4(p.x / viewport.x * 2 - 1, 1 - p.y / viewport.y * 2, 0, 1);
    o.uv = i.uv.x < 0 ? float2(-1) : i.uv + c * i.size;   // uv.x < 0: solid rect
    o.kind = i.pad;
    o.color = float4(i.color & 0xFF, (i.color >> 8) & 0xFF, (i.color >> 16) & 0xFF, i.color >> 24) / 255.0;
    return o;
}

fragment float4 fs(VOut in [[stage_in]], texture2d<float> atlas [[texture(0)]], texture2d<float> pictures [[texture(1)]]) {
    if (in.kind == 1) {   // an emoji: its own colours, stored premultiplied
        float4 c = pictures.read(uint2(in.uv));
        return float4(c.a > 0 ? c.rgb / c.a : c.rgb, c.a * in.color.a);
    }
    float a = in.uv.x < 0 ? 1.0 : atlas.read(uint2(in.uv)).r;
    return float4(in.color.rgb, in.color.a * a);
}

// A comparison uses both texture slots. Blend premultiplied colours before compositing
// over the checkerboard. For a thresholded diff, the first texture holds native deltas.
fragment float4 comparePictures(VOut in [[stage_in]], texture2d<float> prior [[texture(0)]], texture2d<float> current [[texture(1)]]) {
    uint2 p = uint2(in.uv);
    float4 b = current.read(p);
    if (in.kind == 2) {
        float4 c = mix(prior.read(p), b, in.color.a);
        return float4(c.a > 0 ? c.rgb / c.a : c.rgb, c.a);
    }
    if (round(prior.read(p).r * 255) > round(in.color.a * 255)) {
        return float4(in.color.rgb, 1);
    }
    float gray = dot(b.rgb, float3(0.2126, 0.7152, 0.0722));
    return float4(float3(b.a > 0 ? gray / b.a : 0), b.a * 0.36);
}
