// texviews: may a texture without MTLTextureUsagePixelFormatView be seen through another format with the same components?
// Apple's text says so (number, size and order of the components), and Metal compresses only textures without that flag.
// Each pair is done twice, with the flag and without it, and every byte has to be the same:
//   out: drawn as the texture's format, read through the view       in: drawn through the view, read as the texture's format
// Then the time of full screen passes with both, the point of leaving the flag out. No window.
//   clang -O2 -fobjc-arc -framework Metal -framework Foundation arm64-texviews.m -o texviews
//   MTL_DEBUG_LAYER=1 ./texviews       Metal's own checks, a wrong view ends the program. ./texviews wrong: a pair that is not
//   allowed (rgba8 seen as r32), to see that they do. Exit 0 all the same, 1 a difference, 2 setup
#import <Metal/Metal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#define DIE(...) do { printf("SETUP "); printf(__VA_ARGS__); printf("\n"); exit(2); } while (0)
enum { W = 1800, H = 1169 };
typedef struct { const char *name; MTLPixelFormat f; char kind; } Fmt; // kind: f, u or i = how a shader sees it
#define F(n, k) {#n, MTLPixelFormat##n, k}
static const Fmt fam[][5] = {
    {F(BGRA8Unorm, 'f'), F(BGRA8Unorm_sRGB, 'f')},
    {F(RGBA8Unorm, 'f'), F(RGBA8Unorm_sRGB, 'f'), F(RGBA8Uint, 'u'), F(RGBA8Sint, 'i')},
    {F(RGB10A2Unorm, 'f'), F(RGB10A2Uint, 'u')},
    {F(RGBA16Float, 'f'), F(RGBA16Unorm, 'f'), F(RGBA16Snorm, 'f'), F(RGBA16Uint, 'u'), F(RGBA16Sint, 'i')},
    {F(RG16Float, 'f'), F(RG16Unorm, 'f'), F(RG16Uint, 'u'), F(RG16Sint, 'i')},
    {F(RG8Unorm, 'f'), F(RG8Uint, 'u'), F(RG8Sint, 'i')},
    {F(R16Float, 'f'), F(R16Unorm, 'f'), F(R16Uint, 'u')},
    {F(R8Unorm, 'f'), F(R8Uint, 'u'), F(R8Sint, 'i')},
};
static NSString *const src = @"#include <metal_stdlib>\nusing namespace metal;\n"
"struct V { float4 p [[position]]; };\n"
"vertex V vs(uint i [[vertex_id]]) { float2 u = float2((i << 1) & 2, i & 2); return {float4(u * 2 - 1, 0.5, 1)}; }\n"
// flat areas, slopes and noise: what compresses well, a little and not at all
"static float4 pic(float2 p) { uint2 q = uint2(p); if (q.x < 600) return float4(0.25, 0.5, 0.75, 1);\n"
" if (q.x < 1200) return float4(p.x / 1800, p.y / 1169, 0.3, 0.6); uint h = q.x * 73856093u ^ q.y * 19349663u; h ^= h >> 13; h *= 1540483477u; h ^= h >> 15; return float4(h & 255, h >> 8 & 255, h >> 16 & 255, h >> 24) / 255; }\n"
"fragment float4 fs_f(V v [[stage_in]]) { return pic(v.p.xy); }\n"
"fragment uint4 fs_u(V v [[stage_in]]) { return uint4(pic(v.p.xy) * 255); }\n"
"fragment int4 fs_i(V v [[stage_in]]) { return int4(pic(v.p.xy) * 127); }\n"
"fragment float4 fs_copy(V v [[stage_in]], texture2d<float> t [[texture(0)]]) { float4 c = 0; for (uint i = 0; i < 4; i++) c += t.read(min(uint2(v.p.xy) + uint2(i & 1, i >> 1), uint2(1799, 1168))); return c / 4; }\n"
"#define RD(n, T) kernel void n(texture2d<T> t [[texture(0)]], device uint4 *o [[buffer(0)]], uint2 p [[thread_position_in_grid]]) { o[p.y * 1800 + p.x] = as_type<uint4>(t.read(p)); }\n"
"RD(rd_f, float) RD(rd_u, uint) RD(rd_i, int)\n";
static id<MTLDevice> dev; static id<MTLCommandQueue> q; static id<MTLLibrary> lib;

static id<MTLFunction> fn(const char *pre, char kind) {
    id<MTLFunction> f = [lib newFunctionWithName:[NSString stringWithFormat:@"%s_%c", pre, kind]];
    if (!f) DIE("no function %s_%c", pre, kind);
    return f;
}
static id<MTLTexture> tex(MTLPixelFormat f, bool flag) { // on a shared heap, as the driver does it
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:f width:W height:H mipmapped:NO];
    d.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead | (flag ? MTLTextureUsagePixelFormatView : 0);
    d.storageMode = MTLStorageModeShared;
    MTLSizeAndAlign sa = [dev heapTextureSizeAndAlignWithDescriptor:d];
    MTLHeapDescriptor *hd = [MTLHeapDescriptor new]; hd.type = MTLHeapTypePlacement; hd.size = sa.size; hd.storageMode = MTLStorageModeShared;
    hd.hazardTrackingMode = MTLHazardTrackingModeTracked;
    id<MTLTexture> t = [[dev newHeapWithDescriptor:hd] newTextureWithDescriptor:d offset:0];
    if (!t) DIE("no texture of format %d", (int)f);
    return t;
}
static id<MTLRenderPipelineState> rps(id<MTLFunction> f, MTLPixelFormat c) {
    MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new]; NSError *e;
    d.vertexFunction = [lib newFunctionWithName:@"vs"]; d.fragmentFunction = f; d.colorAttachments[0].pixelFormat = c;
    id<MTLRenderPipelineState> p = [dev newRenderPipelineStateWithDescriptor:d error:&e];
    if (!p) DIE("pipeline: %s", e.localizedDescription.UTF8String);
    return p;
}
static void draw(id<MTLCommandBuffer> cb, id<MTLTexture> to, id<MTLRenderPipelineState> p, id<MTLTexture> from) {
    MTLRenderPassDescriptor *d = [MTLRenderPassDescriptor renderPassDescriptor];
    d.colorAttachments[0].texture = to; d.colorAttachments[0].loadAction = MTLLoadActionDontCare; d.colorAttachments[0].storeAction = MTLStoreActionStore;
    id<MTLRenderCommandEncoder> e = [cb renderCommandEncoderWithDescriptor:d];
    [e setRenderPipelineState:p]; if (from) [e setFragmentTexture:from atIndex:0];
    [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3]; [e endEncoding];
}
static void done(id<MTLCommandBuffer> cb) {
    [cb commit]; [cb waitUntilCompleted];
    if (cb.error) DIE("the GPU: %s", cb.error.localizedDescription.UTF8String);
}
// draw as a into a texture of format base, read it as b
static id<MTLBuffer> through(MTLPixelFormat base, bool flag, const Fmt *a, const Fmt *b) {
    id<MTLTexture> t = tex(base, flag), ta = a->f == base ? t : [t newTextureViewWithPixelFormat:a->f], tb = b->f == base ? t : [t newTextureViewWithPixelFormat:b->f];
    if (!ta || !tb) DIE("no view %s / %s", a->name, b->name);
    id<MTLBuffer> o = [dev newBufferWithLength:W * H * 16 options:MTLResourceStorageModeShared]; NSError *e;
    id<MTLComputePipelineState> p = [dev newComputePipelineStateWithFunction:fn("rd", b->kind) error:&e];
    id<MTLCommandBuffer> cb = [q commandBuffer]; draw(cb, ta, rps(fn("fs", a->kind), a->f), nil);
    id<MTLComputeCommandEncoder> c = [cb computeCommandEncoder]; [c setComputePipelineState:p]; [c setTexture:tb atIndex:0]; [c setBuffer:o offset:0 atIndex:0];
    [c dispatchThreads:MTLSizeMake(W, H, 1) threadsPerThreadgroup:MTLSizeMake(8, 8, 1)]; [c endEncoding]; done(cb);
    return o;
}
static double passes(MTLPixelFormat f, bool flag) { // best GPU time of 32 passes that read the one before
    id<MTLTexture> t[2] = {tex(f, flag), tex(f, flag)}; double best = 1e9;
    id<MTLRenderPipelineState> first = rps(fn("fs", 'f'), f), p = rps([lib newFunctionWithName:@"fs_copy"], f);
    for (int r = 0; r < 12; r++) {
        id<MTLCommandBuffer> cb = [q commandBuffer]; draw(cb, t[0], first, nil);
        for (int i = 1; i <= 32; i++) draw(cb, t[i & 1], p, t[~i & 1]);
        done(cb); double ms = (cb.GPUEndTime - cb.GPUStartTime) * 1e3; if (r > 1 && ms < best) best = ms;
    }
    return best;
}
int main(int argc, char **argv) { @autoreleasepool {
    setvbuf(stdout, NULL, _IONBF, 0);
    dev = MTLCreateSystemDefaultDevice(); NSError *e; if (!dev) DIE("no Metal device");
    q = [dev newCommandQueue]; lib = [dev newLibraryWithSource:src options:nil error:&e]; if (!lib) DIE("shaders: %s", e.localizedDescription.UTF8String);
    printf("%s\n", dev.name.UTF8String);
    if (argc > 1 && !strcmp(argv[1], "wrong")) {
        id<MTLTexture> v = [tex(MTLPixelFormatRGBA8Unorm, false) newTextureViewWithPixelFormat:MTLPixelFormatR32Uint];
        printf("rgba8 as r32uint without the flag: %s\n", v ? "a view" : "no view"); return v != nil;
    }
    int pairs = 0, bad = 0;
    for (size_t i = 0; i < sizeof fam / sizeof *fam; i++) for (int k = 1; k < 5 && fam[i][k].name; k++) for (int dir = 0; dir < 2; dir++) @autoreleasepool {
        const Fmt *base = &fam[i][0], *v = &fam[i][k], *a = dir ? v : base, *b = dir ? base : v;
        id<MTLBuffer> w = through(base->f, true, a, b), o = through(base->f, false, a, b);
        const uint32_t *x = w.contents, *y = o.contents; size_t n = 0, first = 0, lit = 0;
        for (size_t j = 0; j < (size_t)W * H * 4; j++) { lit += x[j] != 0; if (x[j] != y[j]) { if (!n++) first = j; } }
        pairs++; if (n || !lit) { bad++; printf("WRONG %s %s %s: %zu of %d values differ, first at %zu, %zu not zero\n", base->name, dir ? "drawn as" : "read as", v->name, n, W * H * 4, first, lit); }
    }
    printf("RESULT %d of %d pairs the same with and without the flag\n", pairs - bad, pairs);
    for (size_t i = 0; i < sizeof fam / sizeof *fam; i++) @autoreleasepool {
        double w = passes(fam[i][0].f, true), o = passes(fam[i][0].f, false), w2 = passes(fam[i][0].f, true), o2 = passes(fam[i][0].f, false);
        w = MIN(w, w2); o = MIN(o, o2); printf("TIME %-14s with the flag %7.3f ms, without %7.3f ms (%.0f%%)\n", fam[i][0].name, w, o, o / w * 100);
    }
    return bad != 0;
} }
