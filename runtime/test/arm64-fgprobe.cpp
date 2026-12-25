/* fgprobe: what a D3D12 device says it can do, and whether AMD's FidelityFX
 * frame generation and upscaler run on it. No window and no swapchain.
 *
 *   fgprobe caps
 *   fgprobe ffx <dir> [out_w out_h render_w render_h frames]
 *
 * <dir> holds AMD's signed libraries from the public FidelityFX SDK
 * (Kits/FidelityFX/signedbin of the tag the game ships, v2.3.0).
 * Exit 0 = every step ran and the made picture is not black.
 * FGPROBE_SKIP=1 leaves the generate step out: that run has to fail.
 *
 * Build (headers from the same SDK, tag v2.4.0, F = its Kits/FidelityFX):
 *   x86_64-w64-mingw32-clang++ -O1 -std=c++17 -w -I$F/api/include -I$F/api -I$F \
 *     -I$F/framegeneration/include -I$F/upscalers/include arm64-fgprobe.cpp \
 *     -o fgprobe.exe -static -ld3d12 -ldxgi -lole32
 * On ARM64 Wine give it a MESA_SHADER_CACHE_DIR of its own.
 */
#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#include <windows.h>
#include <initguid.h>
#include <d3d12.h>
#include <dxgi1_6.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <math.h>
#include "ffx_api.h"
#include "dx12/ffx_api_dx12.h"
#include "ffx_framegeneration.h"
#include "ffx_upscale.h"
#include "dx12/ffx_api_framegeneration_dx12.h"

#define P(...)                                                                                                         \
    do {                                                                                                               \
        printf(__VA_ARGS__);                                                                                           \
        fflush(stdout);                                                                                                \
    } while (0)

static ID3D12Device *dev;
static ID3D12CommandQueue *queue;
static ID3D12CommandAllocator *alloc;
static ID3D12GraphicsCommandList *cl;
static ID3D12Fence *fence;
static HANDLE ev;
static UINT64 fv;

static double now_ms(void) {
    LARGE_INTEGER f, c;
    QueryPerformanceFrequency(&f);
    QueryPerformanceCounter(&c);
    return c.QuadPart * 1000.0 / f.QuadPart;
}

static bool make_device(void) {
    IDXGIFactory4 *fac = NULL;
    HRESULT hr = CreateDXGIFactory2(0, __uuidof(IDXGIFactory4), (void **)&fac);
    P("factory hr=%08lx\n", (unsigned long)hr);
    if (FAILED(hr)) return false;
    IDXGIAdapter1 *ad = NULL;
    for (UINT i = 0; fac->EnumAdapters1(i, &ad) == S_OK; i++) {
        DXGI_ADAPTER_DESC1 d;
        ad->GetDesc1(&d);
        P("adapter %u vendor=%04x device=%04x rev=%x flags=%x vram=%lluMB shared=%lluMB name=%ls\n", i, d.VendorId,
          d.DeviceId, d.Revision, d.Flags, (unsigned long long)(d.DedicatedVideoMemory >> 20),
          (unsigned long long)(d.SharedSystemMemory >> 20), d.Description);
        ad->Release();
    }
    hr = D3D12CreateDevice(NULL, D3D_FEATURE_LEVEL_11_0, __uuidof(ID3D12Device), (void **)&dev);
    P("device hr=%08lx\n", (unsigned long)hr);
    if (FAILED(hr)) return false;
    D3D12_COMMAND_QUEUE_DESC q = {};
    q.Type = D3D12_COMMAND_LIST_TYPE_DIRECT;
    if (FAILED(hr = dev->CreateCommandQueue(&q, __uuidof(ID3D12CommandQueue), (void **)&queue))) {
        P("queue hr=%08lx\n", (unsigned long)hr);
        return false;
    }
    dev->CreateCommandAllocator(D3D12_COMMAND_LIST_TYPE_DIRECT, __uuidof(ID3D12CommandAllocator), (void **)&alloc);
    dev->CreateCommandList(0, D3D12_COMMAND_LIST_TYPE_DIRECT, alloc, NULL, __uuidof(ID3D12GraphicsCommandList),
                           (void **)&cl);
    dev->CreateFence(0, D3D12_FENCE_FLAG_NONE, __uuidof(ID3D12Fence), (void **)&fence);
    ev = CreateEventW(NULL, FALSE, FALSE, NULL);
    return true;
}

static HRESULT submit_wait(void) {
    HRESULT hr = cl->Close();
    if (FAILED(hr)) return hr;
    ID3D12CommandList *l[1] = {cl};
    queue->ExecuteCommandLists(1, l);
    queue->Signal(fence, ++fv);
    if (fence->GetCompletedValue() < fv) {
        fence->SetEventOnCompletion(fv, ev);
        if (WaitForSingleObject(ev, 10000) != WAIT_OBJECT_0) return HRESULT_FROM_WIN32(WAIT_TIMEOUT);
    }
    hr = dev->GetDeviceRemovedReason();
    if (FAILED(hr)) return hr;
    alloc->Reset();
    return cl->Reset(alloc, NULL);
}

template <typename T> static bool feat(D3D12_FEATURE f, const char *name, T *t) {
    HRESULT hr = dev->CheckFeatureSupport(f, t, sizeof *t);
    if (FAILED(hr)) P("%s: not answered hr=%08lx\n", name, (unsigned long)hr);
    return SUCCEEDED(hr);
}

static void caps(void) {
    D3D_FEATURE_LEVEL lv[] = {D3D_FEATURE_LEVEL_12_2, D3D_FEATURE_LEVEL_12_1, D3D_FEATURE_LEVEL_12_0,
                              D3D_FEATURE_LEVEL_11_1, D3D_FEATURE_LEVEL_11_0};
    D3D12_FEATURE_DATA_FEATURE_LEVELS fl = {5, lv};
    if (feat(D3D12_FEATURE_FEATURE_LEVELS, "FeatureLevels", &fl))
        P("MaxFeatureLevel %x\n", fl.MaxSupportedFeatureLevel);
    for (int sm = 0x69; sm >= 0x51; sm--) {
        D3D12_FEATURE_DATA_SHADER_MODEL s = {(D3D_SHADER_MODEL)sm};
        if (SUCCEEDED(dev->CheckFeatureSupport(D3D12_FEATURE_SHADER_MODEL, &s, sizeof s))) {
            P("ShaderModel %x (asked %x)\n", s.HighestShaderModel, sm);
            break;
        }
        if (sm == 0x60) sm = 0x52;
    }
    D3D12_FEATURE_DATA_ROOT_SIGNATURE rs = {D3D_ROOT_SIGNATURE_VERSION_1_1};
    if (feat(D3D12_FEATURE_ROOT_SIGNATURE, "RootSignature", &rs)) P("RootSignature %x\n", rs.HighestVersion);
    D3D12_FEATURE_DATA_ARCHITECTURE1 a = {};
    if (feat(D3D12_FEATURE_ARCHITECTURE1, "Architecture1", &a))
        P("TileBasedRenderer %d UMA %d CacheCoherentUMA %d IsolatedMMU %d\n", a.TileBasedRenderer, a.UMA,
          a.CacheCoherentUMA, a.IsolatedMMU);
    D3D12_FEATURE_DATA_D3D12_OPTIONS o = {};
    if (feat(D3D12_FEATURE_D3D12_OPTIONS, "Options", &o))
        P("O0 DoublePrecision %d LogicOp %d MinPrecision %d TiledTier %d BindingTier %d PSStencilRef %d TypedUAVLoad "
          "%d ROV %d ConsRaster %d VAxStandard %d CrossNode %d HeapTier %d VPRTfromVS %d\n",
          o.DoublePrecisionFloatShaderOps, o.OutputMergerLogicOp, o.MinPrecisionSupport, o.TiledResourcesTier,
          o.ResourceBindingTier, o.PSSpecifiedStencilRefSupported, o.TypedUAVLoadAdditionalFormats, o.ROVsSupported,
          o.ConservativeRasterizationTier, o.StandardSwizzle64KBSupported, o.CrossNodeSharingTier, o.ResourceHeapTier,
          o.VPAndRTArrayIndexFromAnyShaderFeedingRasterizerSupportedWithoutGSEmulation);
    D3D12_FEATURE_DATA_D3D12_OPTIONS1 o1 = {};
    if (feat(D3D12_FEATURE_D3D12_OPTIONS1, "Options1", &o1))
        P("O1 WaveOps %d WaveMin %u WaveMax %u TotalLanes %u ExpandedCompute %d Int64 %d\n", o1.WaveOps,
          o1.WaveLaneCountMin, o1.WaveLaneCountMax, o1.TotalLaneCount, o1.ExpandedComputeResourceStates,
          o1.Int64ShaderOps);
    D3D12_FEATURE_DATA_D3D12_OPTIONS2 o2 = {};
    if (feat(D3D12_FEATURE_D3D12_OPTIONS2, "Options2", &o2))
        P("O2 DepthBounds %d SamplePositions %d\n", o2.DepthBoundsTestSupported, o2.ProgrammableSamplePositionsTier);
    D3D12_FEATURE_DATA_D3D12_OPTIONS3 o3 = {};
    if (feat(D3D12_FEATURE_D3D12_OPTIONS3, "Options3", &o3))
        P("O3 CopyQueueTimestamp %d CastFullyTyped %d WriteBufferImmediate %x ViewInstancing %d Barycentrics %d\n",
          o3.CopyQueueTimestampQueriesSupported, o3.CastingFullyTypedFormatSupported,
          o3.WriteBufferImmediateSupportFlags, o3.ViewInstancingTier, o3.BarycentricsSupported);
    D3D12_FEATURE_DATA_D3D12_OPTIONS4 o4 = {};
    if (feat(D3D12_FEATURE_D3D12_OPTIONS4, "Options4", &o4))
        P("O4 MSAA64KB %d SharedResTier %d Native16Bit %d\n", o4.MSAA64KBAlignedTextureSupported,
          o4.SharedResourceCompatibilityTier, o4.Native16BitShaderOpsSupported);
    D3D12_FEATURE_DATA_D3D12_OPTIONS5 o5 = {};
    if (feat(D3D12_FEATURE_D3D12_OPTIONS5, "Options5", &o5))
        P("O5 SRVOnlyTiled3 %d RenderPassesTier %d RaytracingTier %d\n", o5.SRVOnlyTiledResourceTier3,
          o5.RenderPassesTier, o5.RaytracingTier);
    D3D12_FEATURE_DATA_D3D12_OPTIONS6 o6 = {};
    if (feat(D3D12_FEATURE_D3D12_OPTIONS6, "Options6", &o6))
        P("O6 AdditionalVRS %d PerPrimVRS %d VRSTier %d VRSTile %u BackgroundProcessing %d\n",
          o6.AdditionalShadingRatesSupported, o6.PerPrimitiveShadingRateSupportedWithViewportIndexing,
          o6.VariableShadingRateTier, o6.ShadingRateImageTileSize, o6.BackgroundProcessingSupported);
    D3D12_FEATURE_DATA_D3D12_OPTIONS7 o7 = {};
    if (feat(D3D12_FEATURE_D3D12_OPTIONS7, "Options7", &o7))
        P("O7 MeshShaderTier %d SamplerFeedbackTier %d\n", o7.MeshShaderTier, o7.SamplerFeedbackTier);
    D3D12_FEATURE_DATA_D3D12_OPTIONS8 o8 = {};
    if (feat(D3D12_FEATURE_D3D12_OPTIONS8, "Options8", &o8))
        P("O8 UnalignedBlockTextures %d\n", o8.UnalignedBlockTexturesSupported);
    D3D12_FEATURE_DATA_D3D12_OPTIONS9 o9 = {};
    if (feat(D3D12_FEATURE_D3D12_OPTIONS9, "Options9", &o9))
        P("O9 MeshStats %d MeshFullRange %d Atomic64Typed %d Atomic64GroupShared %d DerivMeshAmp %d WaveMMA %d\n",
          o9.MeshShaderPipelineStatsSupported, o9.MeshShaderSupportsFullRangeRenderTargetArrayIndex,
          o9.AtomicInt64OnTypedResourceSupported, o9.AtomicInt64OnGroupSharedSupported,
          o9.DerivativesInMeshAndAmplificationShadersSupported, o9.WaveMMATier);
    D3D12_FEATURE_DATA_D3D12_OPTIONS11 o11 = {};
    if (feat(D3D12_FEATURE_D3D12_OPTIONS11, "Options11", &o11))
        P("O11 Atomic64OnHeap %d\n", o11.AtomicInt64OnDescriptorHeapResourceSupported);
    D3D12_FEATURE_DATA_D3D12_OPTIONS12 o12 = {};
    if (feat(D3D12_FEATURE_D3D12_OPTIONS12, "Options12", &o12))
        P("O12 EnhancedBarriers %d RelaxedFormatCast %d\n", o12.EnhancedBarriersSupported,
          o12.RelaxedFormatCastingSupported);
    D3D12_FEATURE_DATA_D3D12_OPTIONS13 o13 = {};
    if (feat(D3D12_FEATURE_D3D12_OPTIONS13, "Options13", &o13))
        P("O13 UnrestrictedBufferTexCopy %d InvertedViewport %d TextureCopyBetweenDim %d AlphaBlendFactor %d\n",
          o13.UnrestrictedBufferTextureCopyPitchSupported, o13.InvertedViewportHeightFlipsYSupported,
          o13.TextureCopyBetweenDimensionsSupported, o13.AlphaBlendFactorSupported);
    D3D12_FEATURE_DATA_D3D12_OPTIONS14 o14 = {};
    if (feat(D3D12_FEATURE_D3D12_OPTIONS14, "Options14", &o14))
        P("O14 AdvancedTexOps %d WriteableMSAA %d IndependentStencilRef %d\n", o14.AdvancedTextureOpsSupported,
          o14.WriteableMSAATexturesSupported, o14.IndependentFrontAndBackStencilRefMaskSupported);
    D3D12_FEATURE_DATA_D3D12_OPTIONS16 o16 = {};
    if (feat(D3D12_FEATURE_D3D12_OPTIONS16, "Options16", &o16))
        P("O16 DynamicDepthBias %d GPUUploadHeap %d\n", o16.DynamicDepthBiasSupported, o16.GPUUploadHeapSupported);
    D3D12_FEATURE_DATA_D3D12_OPTIONS21 o21 = {};
    if (feat(D3D12_FEATURE_D3D12_OPTIONS21, "Options21", &o21))
        P("O21 WorkGraphs %d ExecuteIndirectTier %d SampleCmpGrad %d\n", o21.WorkGraphsTier, o21.ExecuteIndirectTier,
          o21.SampleCmpGradientAndBiasSupported);
    for (int t = 0; t < 4; t++) {
        if (t == 1) continue;
        D3D12_COMMAND_QUEUE_DESC q = {};
        q.Type = (D3D12_COMMAND_LIST_TYPE)t;
        for (int pr = 0; pr <= 100; pr += 100) {
            q.Priority = pr;
            ID3D12CommandQueue *x = NULL;
            HRESULT hr = dev->CreateCommandQueue(&q, __uuidof(ID3D12CommandQueue), (void **)&x);
            UINT64 fr = 0;
            HRESULT h2 = x ? x->GetTimestampFrequency(&fr) : E_FAIL;
            P("queue type %d prio %d hr=%08lx timestamp hr=%08lx freq=%llu\n", t, pr, (unsigned long)hr,
              (unsigned long)h2, (unsigned long long)fr);
            if (x) x->Release();
        }
    }
    static const struct {
        DXGI_FORMAT f;
        const char *n;
    } fm[] = {{DXGI_FORMAT_R11G11B10_FLOAT, "R11G11B10F"},
              {DXGI_FORMAT_R16G16B16A16_FLOAT, "RGBA16F"},
              {DXGI_FORMAT_R10G10B10A2_UNORM, "RGB10A2"},
              {DXGI_FORMAT_R8G8B8A8_UNORM, "RGBA8"},
              {DXGI_FORMAT_B8G8R8A8_UNORM, "BGRA8"},
              {DXGI_FORMAT_R16G16_FLOAT, "RG16F"},
              {DXGI_FORMAT_R16G16_UNORM, "RG16"},
              {DXGI_FORMAT_R16G16_SINT, "RG16I"},
              {DXGI_FORMAT_R32_FLOAT, "R32F"},
              {DXGI_FORMAT_R32_UINT, "R32UI"},
              {DXGI_FORMAT_R32G32_UINT, "RG32UI"},
              {DXGI_FORMAT_R16_FLOAT, "R16F"},
              {DXGI_FORMAT_R8_UNORM, "R8"},
              {DXGI_FORMAT_D32_FLOAT_S8X24_UINT, "D32S8"},
              {DXGI_FORMAT_D24_UNORM_S8_UINT, "D24S8"},
              {DXGI_FORMAT_D32_FLOAT, "D32"},
              {DXGI_FORMAT_D16_UNORM, "D16"},
              {DXGI_FORMAT_BC1_UNORM, "BC1"},
              {DXGI_FORMAT_BC6H_UF16, "BC6H"},
              {DXGI_FORMAT_BC7_UNORM, "BC7"},
              {DXGI_FORMAT_R9G9B9E5_SHAREDEXP, "RGB9E5"}};
    for (auto &x : fm) {
        D3D12_FEATURE_DATA_FORMAT_SUPPORT fs = {x.f};
        HRESULT hr = dev->CheckFeatureSupport(D3D12_FEATURE_FORMAT_SUPPORT, &fs, sizeof fs);
        P("format %s hr=%08lx s1=%08x s2=%08x\n", x.n, (unsigned long)hr, fs.Support1, fs.Support2);
    }
}

static void ffx_msg(uint32_t t, const wchar_t *m) { P("  ffx message type %u: %ls\n", t, m); }

static ID3D12Resource *tex(DXGI_FORMAT f, UINT w, UINT h, D3D12_RESOURCE_FLAGS fl, D3D12_RESOURCE_STATES st) {
    D3D12_HEAP_PROPERTIES hp = {};
    hp.Type = D3D12_HEAP_TYPE_DEFAULT;
    D3D12_RESOURCE_DESC d = {};
    d.Dimension = D3D12_RESOURCE_DIMENSION_TEXTURE2D;
    d.Width = w;
    d.Height = h;
    d.DepthOrArraySize = 1;
    d.MipLevels = 1;
    d.Format = f;
    d.SampleDesc.Count = 1;
    d.Flags = fl;
    ID3D12Resource *r = NULL;
    HRESULT hr =
        dev->CreateCommittedResource(&hp, D3D12_HEAP_FLAG_NONE, &d, st, NULL, __uuidof(ID3D12Resource), (void **)&r);
    if (FAILED(hr)) P("texture format %d %ux%u hr=%08lx\n", f, w, h, (unsigned long)hr);
    return r;
}
static void barrier(ID3D12Resource *r, D3D12_RESOURCE_STATES a, D3D12_RESOURCE_STATES b) {
    D3D12_RESOURCE_BARRIER x = {};
    x.Transition.pResource = r;
    x.Transition.Subresource = D3D12_RESOURCE_BARRIER_ALL_SUBRESOURCES;
    x.Transition.StateBefore = a;
    x.Transition.StateAfter = b;
    cl->ResourceBarrier(1, &x);
}

// A moving picture, so that "copied the input" and "made something" can be told
// apart: columns of colour that shift by 16 pixels a frame.
static ID3D12Resource *up;
static UINT up_pitch;
static UINT8 *up_ptr;
static void paint(ID3D12Resource *dst, UINT w, UINT h, int frame, D3D12_RESOURCE_STATES st) {
    UINT pitch = (w * 4 + 255) & ~255u;
    if (!up) {
        D3D12_HEAP_PROPERTIES hp = {};
        hp.Type = D3D12_HEAP_TYPE_UPLOAD;
        D3D12_RESOURCE_DESC d = {};
        d.Dimension = D3D12_RESOURCE_DIMENSION_BUFFER;
        d.Width = (UINT64)pitch * h * 2;
        d.Height = 1;
        d.DepthOrArraySize = 1;
        d.MipLevels = 1;
        d.SampleDesc.Count = 1;
        d.Layout = D3D12_TEXTURE_LAYOUT_ROW_MAJOR;
        dev->CreateCommittedResource(&hp, D3D12_HEAP_FLAG_NONE, &d, D3D12_RESOURCE_STATE_GENERIC_READ, NULL,
                                     __uuidof(ID3D12Resource), (void **)&up);
        up->Map(0, NULL, (void **)&up_ptr);
        up_pitch = pitch;
        for (int k = 0; k < 2; k++)
            for (UINT y = 0; y < h; y++) {
                UINT *row = (UINT *)(up_ptr + (UINT64)pitch * (h * k + y));
                for (UINT x = 0; x < w; x++) {
                    UINT v = (x + k * 16) & 1023;
                    UINT c = ((v ^ (y & 511)) * 1) & 1023;
                    row[x] = c | (v << 10) | ((y & 1023) << 20) | (3u << 30);
                }
            }
    }
    D3D12_TEXTURE_COPY_LOCATION s = {}, t = {};
    s.pResource = up;
    s.Type = D3D12_TEXTURE_COPY_TYPE_PLACED_FOOTPRINT;
    s.PlacedFootprint.Offset = (UINT64)pitch * h * (frame & 1);
    s.PlacedFootprint.Footprint = {DXGI_FORMAT_R10G10B10A2_UNORM, w, h, 1, pitch};
    t.pResource = dst;
    t.Type = D3D12_TEXTURE_COPY_TYPE_SUBRESOURCE_INDEX;
    barrier(dst, st, D3D12_RESOURCE_STATE_COPY_DEST);
    cl->CopyTextureRegion(&t, 0, 0, 0, &s, NULL);
    barrier(dst, D3D12_RESOURCE_STATE_COPY_DEST, st);
}
static bool read_row(ID3D12Resource *src, UINT w, UINT h, D3D12_RESOURCE_STATES st, UINT y, UINT *out) {
    static ID3D12Resource *rb;
    UINT pitch = (w * 4 + 255) & ~255u;
    if (!rb) {
        D3D12_HEAP_PROPERTIES hp = {};
        hp.Type = D3D12_HEAP_TYPE_READBACK;
        D3D12_RESOURCE_DESC d = {};
        d.Dimension = D3D12_RESOURCE_DIMENSION_BUFFER;
        d.Width = (UINT64)pitch * h;
        d.Height = 1;
        d.DepthOrArraySize = 1;
        d.MipLevels = 1;
        d.SampleDesc.Count = 1;
        d.Layout = D3D12_TEXTURE_LAYOUT_ROW_MAJOR;
        dev->CreateCommittedResource(&hp, D3D12_HEAP_FLAG_NONE, &d, D3D12_RESOURCE_STATE_COPY_DEST, NULL,
                                     __uuidof(ID3D12Resource), (void **)&rb);
    }
    D3D12_TEXTURE_COPY_LOCATION s = {}, t = {};
    t.pResource = rb;
    t.Type = D3D12_TEXTURE_COPY_TYPE_PLACED_FOOTPRINT;
    t.PlacedFootprint.Footprint = {DXGI_FORMAT_R10G10B10A2_UNORM, w, h, 1, pitch};
    s.pResource = src;
    s.Type = D3D12_TEXTURE_COPY_TYPE_SUBRESOURCE_INDEX;
    barrier(src, st, D3D12_RESOURCE_STATE_COPY_SOURCE);
    cl->CopyTextureRegion(&t, 0, 0, 0, &s, NULL);
    barrier(src, D3D12_RESOURCE_STATE_COPY_SOURCE, st);
    HRESULT hr = submit_wait();
    if (FAILED(hr)) {
        P("readback hr=%08lx\n", (unsigned long)hr);
        return false;
    }
    UINT8 *p = NULL;
    if (FAILED(rb->Map(0, NULL, (void **)&p))) return false;
    memcpy(out, p + (UINT64)pitch * y, w * 4);
    D3D12_RANGE none = {0, 0};
    rb->Unmap(0, &none);
    return true;
}

struct Fns {
    PfnFfxCreateContext create;
    PfnFfxDestroyContext destroy;
    PfnFfxConfigure configure;
    PfnFfxQuery query;
    PfnFfxDispatch dispatch;
};

static void versions(Fns &f, uint64_t type, const char *name) {
    uint64_t n = 0;
    ffxQueryDescGetVersions q = {};
    q.header.type = FFX_API_QUERY_DESC_TYPE_GET_VERSIONS;
    q.createDescType = type;
    q.device = dev;
    q.outputCount = &n;
    ffxReturnCode_t r = f.query(NULL, &q.header);
    P("versions %s: rc=%u count=%llu\n", name, r, (unsigned long long)n);
    if (!n || n > 16) return;
    uint64_t ids[16] = {};
    const char *nm[16] = {};
    q.versionIds = ids;
    q.versionNames = nm;
    r = f.query(NULL, &q.header);
    for (uint64_t i = 0; i < n; i++)
        P("  %s id=%016llx name=%s\n", name, (unsigned long long)ids[i], nm[i] ? nm[i] : "?");
}

static int ffx(const char *dir, UINT ow, UINT oh, UINT rw, UINT rh, int frames) {
    char path[1024];
    SetDllDirectoryA(dir);
    snprintf(path, sizeof path, "%s\\amd_fidelityfx_loader_dx12.dll", dir);
    HMODULE m = LoadLibraryA(path);
    P("loader %p err=%lu\n", (void *)m, m ? 0 : GetLastError());
    if (!m) return 2;
    Fns f = {(PfnFfxCreateContext)(void *)GetProcAddress(m, "ffxCreateContext"),
             (PfnFfxDestroyContext)(void *)GetProcAddress(m, "ffxDestroyContext"),
             (PfnFfxConfigure)(void *)GetProcAddress(m, "ffxConfigure"),
             (PfnFfxQuery)(void *)GetProcAddress(m, "ffxQuery"),
             (PfnFfxDispatch)(void *)GetProcAddress(m, "ffxDispatch")};
    if (!f.create || !f.destroy || !f.configure || !f.query || !f.dispatch) {
        P("loader lacks an entry\n");
        return 2;
    }
    ffxConfigureDescGlobalDebug gd = {};
    gd.header.type = FFX_API_CONFIGURE_DESC_TYPE_GLOBALDEBUG;
    gd.fpMessage = ffx_msg;
    gd.debugLevel = FFX_API_CONFIGURE_GLOBALDEBUG_LEVEL_VERBOSE;
    P("debug rc=%u\n", f.configure(NULL, &gd.header));
    versions(f, FFX_API_CREATE_CONTEXT_DESC_TYPE_UPSCALE, "upscale");
    versions(f, FFX_API_CREATE_CONTEXT_DESC_TYPE_FRAMEGENERATION, "framegen");
    versions(f, FFX_API_CREATE_CONTEXT_DESC_TYPE_FRAMEGENERATIONSWAPCHAIN_FOR_HWND_DX12, "fgswapchain");

    ffxCreateBackendDX12Desc be = {};
    be.header.type = FFX_API_CREATE_CONTEXT_DESC_TYPE_BACKEND_DX12;
    be.device = dev;
    int bad = 0;
    const bool skip = getenv("FGPROBE_SKIP") != NULL;
    // Upscaler
    ffxContext uc = NULL;
    {
        ffxCreateContextDescUpscale u = {};
        u.header.type = FFX_API_CREATE_CONTEXT_DESC_TYPE_UPSCALE;
        u.header.pNext = &be.header;
        u.maxRenderSize = {rw, rh};
        u.maxUpscaleSize = {ow, oh};
        u.flags = FFX_UPSCALE_ENABLE_HIGH_DYNAMIC_RANGE | FFX_UPSCALE_ENABLE_DEPTH_INVERTED |
                  FFX_UPSCALE_ENABLE_DEPTH_INFINITE | FFX_UPSCALE_ENABLE_AUTO_EXPOSURE;
        u.fpMessage = ffx_msg;
        double t = now_ms();
        ffxReturnCode_t r = f.create(&uc, &u.header, NULL);
        P("STEP upscaler context rc=%u in %.0f ms\n", r, now_ms() - t);
        if (r) {
            bad = 1;
            uc = NULL;
        }
    }
    // Frame generation, without and with async work allowed, as the game may ask either.
    ffxContext fc = NULL;
    for (int as = 0; as < 2; as++) {
        ffxContext c = NULL;
        ffxCreateContextDescFrameGeneration g = {};
        g.header.type = FFX_API_CREATE_CONTEXT_DESC_TYPE_FRAMEGENERATION;
        g.header.pNext = &be.header;
        g.displaySize = {ow, oh};
        g.maxRenderSize = {rw, rh};
        g.backBufferFormat = FFX_API_SURFACE_FORMAT_R10G10B10A2_UNORM;
        g.flags = FFX_FRAMEGENERATION_ENABLE_DEPTH_INVERTED | FFX_FRAMEGENERATION_ENABLE_DEPTH_INFINITE |
                  (as ? FFX_FRAMEGENERATION_ENABLE_ASYNC_WORKLOAD_SUPPORT : 0);
        double t = now_ms();
        ffxReturnCode_t r = f.create(&c, &g.header, NULL);
        P("STEP framegen context async=%d rc=%u in %.0f ms\n", as, r, now_ms() - t);
        if (r) {
            bad = 1;
            continue;
        }
        ffxQueryGetProviderVersion pv = {};
        pv.header.type = FFX_API_QUERY_DESC_TYPE_GET_PROVIDER_VERSION;
        r = f.query(&c, &pv.header);
        P("  provider rc=%u %s\n", r, pv.versionName ? pv.versionName : "?");
        if (fc)
            f.destroy(&c, NULL);
        else
            fc = c;
    }
    const D3D12_RESOURCE_STATES SRV = D3D12_RESOURCE_STATE_NON_PIXEL_SHADER_RESOURCE,
                                UAV = D3D12_RESOURCE_STATE_UNORDERED_ACCESS;
    ID3D12Resource *depth = tex(DXGI_FORMAT_R32_FLOAT, rw, rh, D3D12_RESOURCE_FLAG_ALLOW_UNORDERED_ACCESS, SRV),
                   *mv = tex(DXGI_FORMAT_R16G16_FLOAT, rw, rh, D3D12_RESOURCE_FLAG_ALLOW_UNORDERED_ACCESS, SRV),
                   *col = tex(DXGI_FORMAT_R11G11B10_FLOAT, rw, rh, D3D12_RESOURCE_FLAG_ALLOW_UNORDERED_ACCESS, SRV);
    ID3D12Resource *bb = tex(DXGI_FORMAT_R10G10B10A2_UNORM, ow, oh, D3D12_RESOURCE_FLAG_ALLOW_UNORDERED_ACCESS, SRV),
                   *out = tex(DXGI_FORMAT_R10G10B10A2_UNORM, ow, oh, D3D12_RESOURCE_FLAG_ALLOW_UNORDERED_ACCESS, UAV),
                   *uout = tex(DXGI_FORMAT_R11G11B10_FLOAT, ow, oh, D3D12_RESOURCE_FLAG_ALLOW_UNORDERED_ACCESS, UAV);
    if (!depth || !mv || !col || !bb || !out || !uout) return 3;
    if (uc) { // ---- upscaler, timed on its own
        double tsum = 0;
        int n = 0;
        for (int i = 0; i < frames; i++) {
            ffxDispatchDescUpscale d = {};
            d.header.type = FFX_API_DISPATCH_DESC_TYPE_UPSCALE;
            d.commandList = cl;
            d.color = ffxApiGetResourceDX12(col, FFX_API_RESOURCE_STATE_COMPUTE_READ);
            d.depth = ffxApiGetResourceDX12(depth, FFX_API_RESOURCE_STATE_COMPUTE_READ);
            d.motionVectors = ffxApiGetResourceDX12(mv, FFX_API_RESOURCE_STATE_COMPUTE_READ);
            d.output = ffxApiGetResourceDX12(uout, FFX_API_RESOURCE_STATE_UNORDERED_ACCESS);
            d.motionVectorScale = {(float)rw, (float)rh};
            d.renderSize = {rw, rh};
            d.upscaleSize = {ow, oh};
            d.frameTimeDelta = 16.6f;
            d.preExposure = 1;
            d.reset = i == 0;
            d.cameraNear = 10;
            d.cameraFar = 0;
            d.cameraFovAngleVertical = 1.0f;
            d.viewSpaceToMetersFactor = 0.01f;
            ffxReturnCode_t r = f.dispatch(&uc, &d.header);
            double t = now_ms();
            HRESULT hr = submit_wait();
            if (r || FAILED(hr)) {
                P("STEP upscale dispatch %d rc=%u hr=%08lx\n", i, r, (unsigned long)hr);
                bad = 1;
                break;
            }
            if (i >= frames / 4) {
                tsum += now_ms() - t;
                n++;
            }
        }
        if (n) P("STEP upscale dispatch ok, %d frames, %.2f ms each (submit to done)\n", n, tsum / n);
    }
    if (fc) {
        static UINT r0[8192], r1[8192], ro[8192];
        double tsum = 0;
        int n = 0;
        uint64_t id = 1;
        for (int i = 0; i < frames; i++, id++) {
            ffxConfigureDescFrameGeneration c = {};
            c.header.type = FFX_API_CONFIGURE_DESC_TYPE_FRAMEGENERATION;
            c.frameGenerationEnabled = true;
            c.flags = FFX_FRAMEGENERATION_FLAG_NO_SWAPCHAIN_CONTEXT_NOTIFY;
            c.generationRect = {0, 0, (int)ow, (int)oh};
            c.frameID = id;
            ffxReturnCode_t rc = f.configure(&fc, &c.header);
            ffxDispatchDescFrameGenerationPrepareV2 p = {};
            p.header.type = FFX_API_DISPATCH_DESC_TYPE_FRAMEGENERATION_PREPARE_V2;
            p.frameID = id;
            p.flags = c.flags;
            p.commandList = cl;
            p.renderSize = {rw, rh};
            p.motionVectorScale = {(float)rw, (float)rh};
            p.frameTimeDelta = 16.6f;
            p.reset = i == 0;
            p.cameraNear = 10;
            p.cameraFar = 0;
            p.cameraFovAngleVertical = 1.0f;
            p.viewSpaceToMetersFactor = 0.01f;
            p.depth = ffxApiGetResourceDX12(depth, FFX_API_RESOURCE_STATE_COMPUTE_READ);
            p.motionVectors = ffxApiGetResourceDX12(mv, FFX_API_RESOURCE_STATE_COMPUTE_READ);
            p.cameraUp[1] = 1;
            p.cameraRight[0] = 1;
            p.cameraForward[2] = 1;
            paint(bb, ow, oh, i, SRV);
            ffxReturnCode_t rp = f.dispatch(&fc, &p.header);
            ffxDispatchDescFrameGeneration d = {};
            d.header.type = FFX_API_DISPATCH_DESC_TYPE_FRAMEGENERATION;
            d.commandList = cl;
            d.presentColor = ffxApiGetResourceDX12(bb, FFX_API_RESOURCE_STATE_COMPUTE_READ);
            d.outputs[0] = ffxApiGetResourceDX12(out, FFX_API_RESOURCE_STATE_UNORDERED_ACCESS);
            d.numGeneratedFrames = 1;
            d.reset = i == 0;
            d.minMaxLuminance[1] = 1000;
            d.generationRect = c.generationRect;
            d.frameID = id;
            ffxReturnCode_t rd = skip ? 0 : f.dispatch(&fc, &d.header);
            double t = now_ms();
            HRESULT hr = submit_wait();
            if (i == 0)
                P("  first frame rc configure=%u prepare=%u generate=%u hr=%08lx\n", rc, rp, rd, (unsigned long)hr);
            if (rc || rp || rd || FAILED(hr)) {
                P("STEP framegen dispatch %d rc=%u/%u/%u hr=%08lx\n", i, rc, rp, rd, (unsigned long)hr);
                bad = 1;
                break;
            }
            if (i >= frames / 4) {
                tsum += now_ms() - t;
                n++;
            }
        }
        if (n) {
            P("STEP framegen dispatch ok, %d frames, %.2f ms each (submit to done, with one copy of the picture)\n", n,
              tsum / n);
            UINT y = oh / 2;
            if (read_row(out, ow, oh, UAV, y, ro)) {
                memcpy(r0, up_ptr + (UINT64)up_pitch * y, ow * 4);
                memcpy(r1, up_ptr + (UINT64)up_pitch * (oh + y), ow * 4);
                UINT z = 0, e0 = 0, e1 = 0;
                for (UINT x = 0; x < ow; x++) {
                    z += (ro[x] & 0x3fffffff) == 0;
                    e0 += ro[x] == r0[x];
                    e1 += ro[x] == r1[x];
                }
                P("  middle row of the made picture: %u of %u black, %u equal to one input, %u equal to the other\n", z,
                  ow, e0, e1);
                if (z == ow) {
                    P("STEP framegen picture is black\n");
                    bad = 1;
                }
            }
        }
        f.destroy(&fc, NULL);
    }
    if (uc) f.destroy(&uc, NULL);
    P("RESULT ffx %s\n", bad ? "FAILED" : "ok");
    return bad;
}

int main(int argc, char **argv) {
    setvbuf(stdout, NULL, _IONBF, 0);
    if (argc < 2) {
        P("usage: fgprobe caps | ffx <dir> [ow oh rw rh frames]\n");
        return 64;
    }
    if (!make_device()) return 1;
    int rc = 0;
    if (!strcmp(argv[1], "caps"))
        caps();
    else if (!strcmp(argv[1], "ffx") && argc > 2)
        rc = ffx(argv[2], argc > 3 ? atoi(argv[3]) : 1920, argc > 4 ? atoi(argv[4]) : 1080,
                 argc > 5 ? atoi(argv[5]) : 960, argc > 6 ? atoi(argv[6]) : 540, argc > 7 ? atoi(argv[7]) : 40);
    else
        rc = 64;
    P("end rc=%d\n", rc);
    return rc;
}
