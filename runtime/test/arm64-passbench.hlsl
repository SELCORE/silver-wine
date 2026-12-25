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

// one kind of shader work each, over the whole target; work = loop count
StructuredBuffer<float4> rows : register(t1);
ByteAddressBuffer raw : register(t2);
Texture2D<float4> many[] : register(t0, space1);
RWByteAddressBuffer sums : register(u1);
groupshared float4 gs[64];

[numthreads(8, 8, 1)]
void cs_alu(uint3 id : SV_DispatchThreadID) {
    float4 a = float4(id.xy * inv, 0.3, 0.7);
    for (uint i = 0; i < work; i++) a = frac(a.yzwx * 1.31 + sqrt(abs(a.zwxy)) * 0.7 + 0.013 * i);
    dst[id.xy] = a + 0.01;
}
[numthreads(8, 8, 1)]
void cs_rows(uint3 id : SV_DispatchThreadID) {
    float4 a = 0;
    uint k = id.x * 7 + id.y * 131;
    for (uint i = 0; i < work; i++) { a += rows[k & 65535]; k = k * 5 + 17 + i; }
    dst[id.xy] = a / work + 0.01;
}
[numthreads(8, 8, 1)]
void cs_raw(uint3 id : SV_DispatchThreadID) {
    float4 a = 0;
    uint k = id.x * 7 + id.y * 131;
    for (uint i = 0; i < work; i++) { a += asfloat(raw.Load4((k & 65535) * 16)); k = k * 5 + 17 + i; }
    dst[id.xy] = a / work + 0.01;
}
[numthreads(8, 8, 1)]
void cs_many(uint3 id : SV_DispatchThreadID) {
    float4 a = 0;
    for (uint i = 0; i < work; i++) {
        uint k = (id.x / 8 + id.y / 8 + i) & 7;
        a += many[NonUniformResourceIndex(k)].SampleLevel(s, (id.xy + 0.5) * inv + inv * i, 0);
    }
    dst[id.xy] = a / work + 0.01;
}
[numthreads(8, 8, 1)]
void cs_atomic(uint3 id : SV_DispatchThreadID) {
    uint a = 0, o;
    for (uint i = 0; i < work; i++) { sums.InterlockedAdd(((id.x * 13 + id.y * 7 + i * 97) & 65535) * 4, 1, o); a += o & 1; }
    dst[id.xy] = float4(a, 1, 1, 1) / work + 0.01;
}
[numthreads(8, 8, 1)]
void cs_group(uint3 id : SV_DispatchThreadID, uint gi : SV_GroupIndex) {
    gs[gi] = float4(id.xy * inv, 1, 1);
    for (uint i = 0; i < work; i++) {
        GroupMemoryBarrierWithGroupSync();
        float4 v = gs[(gi + 9 + i) & 63];
        GroupMemoryBarrierWithGroupSync();
        gs[gi] = v * 0.99 + 0.01;
    }
    dst[id.xy] = gs[gi] + 0.01;
}
[numthreads(8, 8, 1)]
void cs_wave(uint3 id : SV_DispatchThreadID) {
    float a = id.x * inv.x;
    for (uint i = 0; i < work; i++) a = frac(WaveActiveSum(a) * 0.37 + WavePrefixSum(a) * 0.11 + WaveReadLaneFirst(a) + 0.1);
    dst[id.xy] = a + 0.01;
}

// the same reads through descriptor tables, where the driver has a size to check
StructuredBuffer<float4> trows : register(t3);
Buffer<float4> typed : register(t4);
cbuffer Big : register(b1) { float4 big[4096]; };

[numthreads(8, 8, 1)]
void cs_trows(uint3 id : SV_DispatchThreadID) {
    float4 a = 0;
    uint k = id.x * 7 + id.y * 131;
    for (uint i = 0; i < work; i++) { a += trows[k & 65535]; k = k * 5 + 17 + i; }
    dst[id.xy] = a / work + 0.01;
}
[numthreads(8, 8, 1)]
void cs_typed(uint3 id : SV_DispatchThreadID) {
    float4 a = 0;
    uint k = id.x * 7 + id.y * 131;
    for (uint i = 0; i < work; i++) { a += typed[k & 65535]; k = k * 5 + 17 + i; }
    dst[id.xy] = a / work + 0.01;
}
[numthreads(8, 8, 1)]
void cs_cbv(uint3 id : SV_DispatchThreadID) {
    float4 a = 0;
    uint k = id.x * 7 + id.y * 131;
    for (uint i = 0; i < work; i++) { a += big[k & 4095]; k = k * 5 + 17 + i; }
    dst[id.xy] = a / work + 0.01;
}
[numthreads(8, 8, 1)]
void cs_fetch(uint3 id : SV_DispatchThreadID) {
    float4 a = 0;
    for (uint i = 0; i < work; i++) a += src.Load(int3(id.xy + uint2(i % 4, i / 4), 0));
    dst[id.xy] = a / work + 0.01;
}
