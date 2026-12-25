// shaders of arm64-passbench.cpp
cbuffer C : register(b0) { uint n; uint work; float2 inv; };
Texture2D<float4> src : register(t0);
RWTexture2D<float4> dst : register(u0);
SamplerState s : register(s0);

struct V { float4 p : SV_Position; float2 uv : TEXCOORD0; };

V vs_full(uint id : SV_VertexID) {
    V o;
    o.uv = float2((id << 1) & 2, id & 2);
    o.p = float4(o.uv * float2(2, -2) + float2(-1, 1), 0.5, 1);
    return o;
}

// n x n small quads over the whole target, with some arithmetic per vertex
V vs_grid(uint id : SV_VertexID) {
    static const uint2 q[6] = { uint2(0,0), uint2(1,0), uint2(0,1), uint2(0,1), uint2(1,0), uint2(1,1) };
    uint cell = id / 6;
    float2 g = (float2(cell % n, cell / n) + q[id % 6]) / n;
    float z = 0;
    for (uint i = 0; i < work; i++) z = frac(z * 1.37 + sin(g.x * 9 + i) * cos(g.y * 7 - z));
    V o;
    o.uv = g;
    o.p = float4(g * float2(2, -2) + float2(-1, 1), 0.2 + 0.5 * z, 1);
    return o;
}

float4 ps_flat(V i) : SV_Target { return float4(0.2 + 0.6 * i.uv, 0.4, 1); }

float4 taps(float2 uv) {
    float4 c = 0;
    for (uint i = 0; i < work; i++) c += src.SampleLevel(s, uv + inv * float2(i % 4, i / 4), 0);
    return c / work + 0.01;
}
float4 ps_taps(V i) : SV_Target { return taps(i.uv); }

[numthreads(8, 8, 1)]
void cs_taps(uint3 id : SV_DispatchThreadID) { dst[id.xy] = taps((id.xy + 0.5) * inv); }
