/* passbench: GPU time of small D3D12 pass chains that look like parts of a game
 * frame. No window, no swapchain. Run the same exe on two Wines, in turns, and
 * compare case by case: a case that is slow on one side only names the part of
 * the driver to look at.
 *
 *   passbench [case [w h rounds]]      without a case: all of them
 *
 * "empty" is the cost of a submit with next to nothing in it: take it off the others.
 * Each case is recorded once and submitted <rounds> times; the time is submit to
 * fence. RESULT <case> <median ms> <min ms> ok|BLACK. Exit 0 = no case was black.
 * [tiny_]submits[_new] / [tiny_]lists[_new]: 128 small lists one by one or in one call;
 * _new records them again for each round, and <case>_rec is the time that takes (CPU).
 * [tiny_]one_list: the same work as [tiny_]lists in a single list.
 * free / indirect: the same dispatches with sizes from the list or from a buffer.
 * PASSBENCH_SKIP=1 leaves the draws and dispatches out: that run has to fail.
 *
 * Build:
 *   x86_64-w64-mingw32-clang++ -O1 -std=c++17 arm64-passbench.cpp -o passbench.exe \
 *     -static -ld3d12 -ldxgi
 * arm64-passbench.h holds the shaders of arm64-passbench.hlsl, each compiled with
 *   dxc -T <vs|ps|cs>_6_0 -E <name> arm64-passbench.hlsl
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
#include <algorithm>
#include <string>
#include <vector>
#include "arm64-passbench.h"

#define P(...)                                                                                                         \
    do {                                                                                                               \
        printf(__VA_ARGS__);                                                                                           \
        fflush(stdout);                                                                                                \
    } while (0)
#define CK(x)                                                                                                          \
    do {                                                                                                               \
        HRESULT hr_ = (x);                                                                                             \
        if (FAILED(hr_)) {                                                                                             \
            P("FAILED %s:%d hr=%08lx %s\n", __FILE__, __LINE__, (unsigned long)hr_, #x);                               \
            exit(3);                                                                                                   \
        }                                                                                                              \
    } while (0)

enum { TEX = 9 }; /* passes of a chain + 1 */
enum Kind { PLAIN, UAV, TYPELESS };

static const D3D12_RESOURCE_STATES RT = D3D12_RESOURCE_STATE_RENDER_TARGET, PS = D3D12_RESOURCE_STATE_PIXEL_SHADER_RESOURCE,
                                   NPS = D3D12_RESOURCE_STATE_NON_PIXEL_SHADER_RESOURCE,
                                   UA = D3D12_RESOURCE_STATE_UNORDERED_ACCESS, SRC = D3D12_RESOURCE_STATE_COPY_SOURCE;
static const DXGI_FORMAT FMT = DXGI_FORMAT_R16G16B16A16_FLOAT;

static ID3D12Device *dev;
static ID3D12RootSignature *rs;
static ID3D12PipelineState *p_full, *p_grid, *p_cs;
static ID3D12Resource *buf_rows, *buf_sums;
static struct Kernel {
    const char *name;
    const void *code;
    SIZE_T size;
    UINT work;
    ID3D12PipelineState *p;
} kernels[] = {
#define K(n, w) {#n, g_cs_##n, sizeof(g_cs_##n), w}
    K(alu, 256), K(rows, 48), K(raw, 48), K(many, 32), K(atomic, 16), K(group, 24), K(wave, 24),
    K(trows, 48), K(typed, 48), K(cbv, 48), K(fetch, 16),
#undef K
};
static ID3D12DescriptorHeap *h_srv, *h_rtv, *h_dsv;
static UINT W = 1800, H = 1169, ROUNDS = 12, i_srv, i_rtv;
static bool skip;

struct Queue {
    ID3D12CommandQueue *q;
    ID3D12Fence *f;
    UINT64 v;
    HANDLE ev;
    void make(D3D12_COMMAND_LIST_TYPE t, INT prio) {
        D3D12_COMMAND_QUEUE_DESC d = {t, prio, D3D12_COMMAND_QUEUE_FLAG_NONE, 0};
        CK(dev->CreateCommandQueue(&d, IID_PPV_ARGS(&q)));
        CK(dev->CreateFence(0, D3D12_FENCE_FLAG_NONE, IID_PPV_ARGS(&f)));
        ev = CreateEventA(NULL, FALSE, FALSE, NULL);
        v = 0;
    }
    void run(ID3D12GraphicsCommandList *l) {
        ID3D12CommandList *c = l;
        q->ExecuteCommandLists(1, &c);
        CK(q->Signal(f, ++v));
    }
    void wait() {
        if (f->GetCompletedValue() >= v) return;
        CK(f->SetEventOnCompletion(v, ev));
        if (WaitForSingleObject(ev, 20000)) {
            P("FAILED: the GPU did not finish in 20 s\n");
            exit(4);
        }
    }
} gq, cq;

struct List {
    ID3D12CommandAllocator *a;
    ID3D12GraphicsCommandList *l;
    D3D12_COMMAND_LIST_TYPE type;
    explicit List(D3D12_COMMAND_LIST_TYPE t) : type(t) {
        CK(dev->CreateCommandAllocator(t, IID_PPV_ARGS(&a)));
        CK(dev->CreateCommandList(0, t, a, NULL, IID_PPV_ARGS(&l)));
        bind();
    }
    void bind() {
        l->SetDescriptorHeaps(1, &h_srv);
        l->SetComputeRootSignature(rs);
        if (type == D3D12_COMMAND_LIST_TYPE_DIRECT) l->SetGraphicsRootSignature(rs);
    }
    /* only once the GPU is done with it */
    void reset() {
        CK(a->Reset());
        CK(l->Reset(a, NULL));
        bind();
    }
    ~List() {
        l->Release();
        a->Release();
    }
};

static double now_ms() {
    LARGE_INTEGER f, c;
    QueryPerformanceFrequency(&f);
    QueryPerformanceCounter(&c);
    return c.QuadPart * 1000.0 / f.QuadPart;
}

static ID3D12Resource *committed(const D3D12_RESOURCE_DESC &d, D3D12_HEAP_TYPE t, D3D12_RESOURCE_STATES st) {
    D3D12_HEAP_PROPERTIES hp = {t};
    ID3D12Resource *r;
    CK(dev->CreateCommittedResource(&hp, D3D12_HEAP_FLAG_NONE, &d, st, NULL, IID_PPV_ARGS(&r)));
    return r;
}

static D3D12_RESOURCE_DESC tex_desc(DXGI_FORMAT f, D3D12_RESOURCE_FLAGS fl) {
    D3D12_RESOURCE_DESC d = {};
    d.Dimension = D3D12_RESOURCE_DIMENSION_TEXTURE2D;
    d.Width = W;
    d.Height = H;
    d.DepthOrArraySize = d.MipLevels = 1;
    d.SampleDesc.Count = 1;
    d.Format = f;
    d.Flags = fl;
    return d;
}

static D3D12_GPU_DESCRIPTOR_HANDLE gpu(UINT i) {
    D3D12_GPU_DESCRIPTOR_HANDLE h = h_srv->GetGPUDescriptorHandleForHeapStart();
    h.ptr += (UINT64)i * i_srv;
    return h;
}
static D3D12_CPU_DESCRIPTOR_HANDLE cpu(ID3D12DescriptorHeap *hp, UINT i, UINT inc) {
    D3D12_CPU_DESCRIPTOR_HANDLE h = hp->GetCPUDescriptorHandleForHeapStart();
    h.ptr += (SIZE_T)i * inc;
    return h;
}

/* one set of chain textures; base = its first descriptor slot */
struct Set {
    ID3D12Resource *t[TEX];
    UINT base;
    Set(UINT b, Kind k) : base(b) {
        D3D12_RESOURCE_FLAGS fl = D3D12_RESOURCE_FLAG_ALLOW_RENDER_TARGET;
        if (k != PLAIN) fl |= D3D12_RESOURCE_FLAG_ALLOW_UNORDERED_ACCESS;
        D3D12_RESOURCE_DESC d = tex_desc(k == TYPELESS ? DXGI_FORMAT_R16G16B16A16_TYPELESS : FMT, fl);
        for (UINT i = 0; i < TEX; i++) {
            t[i] = committed(d, D3D12_HEAP_TYPE_DEFAULT, RT);
            D3D12_SHADER_RESOURCE_VIEW_DESC s = {FMT, D3D12_SRV_DIMENSION_TEXTURE2D, D3D12_DEFAULT_SHADER_4_COMPONENT_MAPPING};
            s.Texture2D.MipLevels = 1;
            dev->CreateShaderResourceView(t[i], &s, cpu(h_srv, base + i, i_srv));
            if (k != PLAIN) {
                D3D12_UNORDERED_ACCESS_VIEW_DESC u = {FMT, D3D12_UAV_DIMENSION_TEXTURE2D};
                dev->CreateUnorderedAccessView(t[i], NULL, &u, cpu(h_srv, base + TEX + i, i_srv));
            }
            D3D12_RENDER_TARGET_VIEW_DESC r = {FMT, D3D12_RTV_DIMENSION_TEXTURE2D};
            dev->CreateRenderTargetView(t[i], &r, cpu(h_rtv, base + i, i_rtv));
        }
    }
    ~Set() {
        for (auto r : t) r->Release();
    }
};

static void move(ID3D12GraphicsCommandList *l, ID3D12Resource *r, D3D12_RESOURCE_STATES a, D3D12_RESOURCE_STATES b) {
    D3D12_RESOURCE_BARRIER x = {D3D12_RESOURCE_BARRIER_TYPE_TRANSITION};
    x.Transition = {r, D3D12_RESOURCE_BARRIER_ALL_SUBRESOURCES, a, b};
    l->ResourceBarrier(1, &x);
}

static void constants(ID3D12GraphicsCommandList *l, bool compute, UINT n, UINT work) {
    struct {
        UINT n, work;
        float x, y;
    } c = {n, work, 1.0f / W, 1.0f / H};
    if (compute) l->SetComputeRoot32BitConstants(0, 4, &c, 0);
    else l->SetGraphicsRoot32BitConstants(0, 4, &c, 0);
}

/* one render pass into t[i]: grid quads if grid, then a fullscreen draw reading t[i-1] if taps */
static void pass(ID3D12GraphicsCommandList *l, Set &s, UINT i, UINT grid, UINT vwork, UINT taps) {
    static const float zero[4] = {};
    D3D12_CPU_DESCRIPTOR_HANDLE r = cpu(h_rtv, s.base + i, i_rtv), d = h_dsv->GetCPUDescriptorHandleForHeapStart();
    D3D12_VIEWPORT v = {0, 0, (float)W, (float)H, 0, 1};
    D3D12_RECT sc = {0, 0, (LONG)W, (LONG)H};
    l->OMSetRenderTargets(1, &r, FALSE, &d);
    l->RSSetViewports(1, &v);
    l->RSSetScissorRects(1, &sc);
    l->IASetPrimitiveTopology(D3D_PRIMITIVE_TOPOLOGY_TRIANGLELIST);
    l->ClearRenderTargetView(r, zero, 0, NULL);
    l->ClearDepthStencilView(d, D3D12_CLEAR_FLAG_DEPTH, 1, 0, 0, NULL);
    if (skip) return;
    if (grid) {
        l->SetPipelineState(p_grid);
        constants(l, false, grid, vwork);
        l->DrawInstanced(grid * grid * 6, 1, 0, 0);
    }
    if (taps) {
        l->SetPipelineState(p_full);
        constants(l, false, 1, taps);
        l->SetGraphicsRootDescriptorTable(1, gpu(s.base + i - 1));
        l->DrawInstanced(3, 1, 0, 0);
    }
}

static void dispatch(ID3D12GraphicsCommandList *l, Set &s, UINT from, UINT to, UINT taps) {
    if (skip) return;
    l->SetPipelineState(p_cs);
    constants(l, true, 1, taps);
    l->SetComputeRootDescriptorTable(1, gpu(s.base + from));
    l->SetComputeRootDescriptorTable(2, gpu(s.base + TEX + to));
    l->Dispatch((W + 7) / 8, (H + 7) / 8, 1);
}

/* the picture the chain ends in; every texture is in state RT between submits */
static bool black(Set &s, UINT i) {
    D3D12_RESOURCE_DESC d = {};
    UINT pitch = (W * 8 + 255) & ~255u;
    d.Dimension = D3D12_RESOURCE_DIMENSION_BUFFER;
    d.Width = pitch;
    d.Height = d.DepthOrArraySize = d.MipLevels = 1;
    d.SampleDesc.Count = 1;
    d.Layout = D3D12_TEXTURE_LAYOUT_ROW_MAJOR;
    ID3D12Resource *b = committed(d, D3D12_HEAP_TYPE_READBACK, D3D12_RESOURCE_STATE_COPY_DEST);
    List l(D3D12_COMMAND_LIST_TYPE_DIRECT);
    move(l.l, s.t[i], RT, SRC);
    D3D12_TEXTURE_COPY_LOCATION a = {s.t[i], D3D12_TEXTURE_COPY_TYPE_SUBRESOURCE_INDEX}, c = {b, D3D12_TEXTURE_COPY_TYPE_PLACED_FOOTPRINT};
    c.PlacedFootprint.Footprint = {FMT, W, 1, 1, pitch};
    D3D12_BOX box = {0, H / 2, 0, W, H / 2 + 1, 1};
    l.l->CopyTextureRegion(&c, 0, 0, 0, &a, &box);
    move(l.l, s.t[i], SRC, RT);
    CK(l.l->Close());
    gq.run(l.l);
    gq.wait();
    UINT16 *m;
    UINT zero = 0;
    CK(b->Map(0, NULL, (void **)&m));
    for (UINT x = 0; x < W; x++) zero += !(m[x * 4] & 0x7fff);
    b->Unmap(0, NULL);
    b->Release();
    return zero > W / 20;
}

static bool report(const char *name, std::vector<double> &t, bool bad) {
    std::sort(t.begin(), t.end());
    P("RESULT %-14s %8.3f %8.3f %s\n", name, t[t.size() / 2], t[0], bad ? "BLACK" : "ok");
    return !bad;
}

/* graphics chain of TEX-1 passes, or a compute chain */
static bool chain(const char *name, Kind k, UINT grid, UINT vwork, UINT taps, D3D12_RESOURCE_STATES read, bool compute) {
    Set s(0, k);
    List l(D3D12_COMMAND_LIST_TYPE_DIRECT);
    pass(l.l, s, 0, 64, 1, 0);
    for (UINT i = 1; i < TEX; i++) {
        move(l.l, s.t[i - 1], RT, read);
        if (compute) {
            move(l.l, s.t[i], RT, UA);
            dispatch(l.l, s, i - 1, i, taps);
            move(l.l, s.t[i], UA, RT);
        } else {
            pass(l.l, s, i, grid, vwork, taps);
        }
        move(l.l, s.t[i - 1], read, RT);
    }
    CK(l.l->Close());
    std::vector<double> t;
    for (UINT r = 0; r < ROUNDS + 2; r++) {
        double a = now_ms();
        gq.run(l.l);
        gq.wait();
        if (r >= 2) t.push_back(now_ms() - a);
    }
    return report(name, t, black(s, TEX - 1));
}

/* eight dispatches that do not depend on each other */
static bool independent(const char *name, UINT taps) {
    Set s(0, UAV);
    List l(D3D12_COMMAND_LIST_TYPE_DIRECT);
    pass(l.l, s, 0, 64, 1, 0);
    move(l.l, s.t[0], RT, NPS);
    for (UINT i = 1; i < TEX; i++) move(l.l, s.t[i], RT, UA);
    for (UINT i = 1; i < TEX; i++) dispatch(l.l, s, 0, i, taps);
    for (UINT i = 1; i < TEX; i++) move(l.l, s.t[i], UA, RT);
    move(l.l, s.t[0], NPS, RT);
    CK(l.l->Close());
    std::vector<double> t;
    for (UINT r = 0; r < ROUNDS + 2; r++) {
        double a = now_ms();
        gq.run(l.l);
        gq.wait();
        if (r >= 2) t.push_back(now_ms() - a);
    }
    return report(name, t, black(s, TEX - 1));
}

static bool timed(const char *name, List &l, Set &s, UINT last) {
    CK(l.l->Close());
    std::vector<double> t;
    for (UINT r = 0; r < ROUNDS + 2; r++) {
        double a = now_ms();
        gq.run(l.l);
        gq.wait();
        if (r >= 2) t.push_back(now_ms() - a);
    }
    return report(name, t, black(s, last));
}

/* the same kind of shader work four times over the whole target */
static bool kernel(const Kernel &k) {
    Set s(0, UAV);
    List l(D3D12_COMMAND_LIST_TYPE_DIRECT);
    pass(l.l, s, 0, 64, 1, 0);
    for (UINT i = 0; i < TEX - 1; i++) move(l.l, s.t[i], RT, NPS);
    move(l.l, s.t[TEX - 1], RT, UA);
    for (UINT i = 0; i < 4 && !skip; i++) {
        D3D12_RESOURCE_BARRIER u = {D3D12_RESOURCE_BARRIER_TYPE_UAV};
        l.l->SetPipelineState(k.p);
        constants(l.l, true, 1, k.work);
        l.l->SetComputeRootDescriptorTable(1, gpu(s.base));
        l.l->SetComputeRootDescriptorTable(2, gpu(s.base + TEX + TEX - 1));
        l.l->SetComputeRootDescriptorTable(3, gpu(s.base));
        l.l->SetComputeRootDescriptorTable(7, gpu(4 * TEX));
        l.l->SetComputeRootDescriptorTable(8, gpu(4 * TEX + 2));
        l.l->SetComputeRootShaderResourceView(4, buf_rows->GetGPUVirtualAddress());
        l.l->SetComputeRootShaderResourceView(5, buf_rows->GetGPUVirtualAddress());
        l.l->SetComputeRootUnorderedAccessView(6, buf_sums->GetGPUVirtualAddress());
        l.l->Dispatch((W + 7) / 8, (H + 7) / 8, 1);
        l.l->ResourceBarrier(1, &u);
    }
    for (UINT i = 0; i < TEX - 1; i++) move(l.l, s.t[i], NPS, RT);
    move(l.l, s.t[TEX - 1], UA, RT);
    return timed(k.name, l, s, TEX - 1);
}

/* many small things: draws with a table change each, passes that keep what the
 * target holds, dispatches that wait for each other */
static void small_draws(ID3D12GraphicsCommandList *l, Set &s, UINT count) {
    for (UINT i = 1; i < TEX; i++) move(l, s.t[i], RT, PS);
    pass(l, s, 0, 64, 1, 0);
    l->SetPipelineState(p_grid);
    for (UINT i = 0; i < count && !skip; i++) {
        constants(l, false, 8, 1 + i % 4);
        l->SetGraphicsRootDescriptorTable(1, gpu(s.base + 1 + i % (TEX - 1)));
        l->DrawInstanced(8 * 8 * 6, 1, 0, 0);
    }
    for (UINT i = 1; i < TEX; i++) move(l, s.t[i], PS, RT);
}

static bool many_draws(const char *name, UINT count) {
    Set s(0, PLAIN);
    List l(D3D12_COMMAND_LIST_TYPE_DIRECT);
    small_draws(l.l, s, count);
    return timed(name, l, s, 0);
}

/* the same, recorded for each round */
static bool new_draws(const char *name, UINT count) {
    Set s(0, PLAIN);
    List l(D3D12_COMMAND_LIST_TYPE_DIRECT);
    CK(l.l->Close());
    std::vector<double> t, rec;
    for (UINT r = 0; r < ROUNDS + 2; r++) {
        l.reset();
        double a = now_ms();
        small_draws(l.l, s, count);
        CK(l.l->Close());
        double b = now_ms();
        gq.run(l.l);
        gq.wait();
        if (r >= 2) t.push_back(now_ms() - b), rec.push_back(b - a);
    }
    report((std::string(name) + "_rec").c_str(), rec, false);
    return report(name, t, black(s, 0));
}

static bool many_passes(const char *name, UINT count) {
    Set s(0, PLAIN);
    List l(D3D12_COMMAND_LIST_TYPE_DIRECT);
    pass(l.l, s, 0, 64, 1, 0);
    pass(l.l, s, 1, 64, 1, 0);
    l.l->SetPipelineState(p_grid);
    constants(l.l, false, 8, 1);
    for (UINT i = 0; i < count && !skip; i++) {
        D3D12_CPU_DESCRIPTOR_HANDLE r = cpu(h_rtv, s.base + i % 2, i_rtv), d = h_dsv->GetCPUDescriptorHandleForHeapStart();
        l.l->OMSetRenderTargets(1, &r, FALSE, &d);
        l.l->DrawInstanced(8 * 8 * 6, 1, 0, 0);
    }
    return timed(name, l, s, 1);
}

static bool many_dispatches(const char *name, UINT count) {
    Set s(0, UAV);
    List l(D3D12_COMMAND_LIST_TYPE_DIRECT);
    pass(l.l, s, 0, 64, 1, 0);
    pass(l.l, s, 1, 64, 1, 0);
    move(l.l, s.t[0], RT, NPS);
    move(l.l, s.t[1], RT, UA);
    l.l->SetPipelineState(p_cs);
    constants(l.l, true, 1, 1);
    l.l->SetComputeRootDescriptorTable(1, gpu(s.base));
    l.l->SetComputeRootDescriptorTable(2, gpu(s.base + TEX + 1));
    for (UINT i = 0; i < count && !skip; i++) {
        D3D12_RESOURCE_BARRIER u = {D3D12_RESOURCE_BARRIER_TYPE_UAV};
        l.l->Dispatch(8, 8, 1);
        l.l->ResourceBarrier(1, &u);
    }
    move(l.l, s.t[1], UA, RT);
    move(l.l, s.t[0], NPS, RT);
    return timed(name, l, s, 1);
}

/* small lists handed over one by one, or all in one call. tiny: one small dispatch each
 * instead of a render pass with clears, so the list itself is the cost. A driver may keep
 * what a list holds and record it again when it comes a second time, which a game never
 * does, so again = false records every list anew for each round (<case>_rec: that time) */
static void small_list(ID3D12GraphicsCommandList *l, Set &s, UINT i, bool tiny) {
    if (!tiny || i < 2) return pass(l, s, i % 2, 64, 1, 0);
    move(l, s.t[0], RT, NPS);
    move(l, s.t[2], RT, UA);
    l->SetPipelineState(p_cs);
    constants(l, true, 1, 1);
    l->SetComputeRootDescriptorTable(1, gpu(s.base));
    l->SetComputeRootDescriptorTable(2, gpu(s.base + TEX + 2));
    if (!skip) l->Dispatch(8, 8, 1);
    move(l, s.t[2], UA, RT);
    move(l, s.t[0], NPS, RT);
}

/* what [tiny_]lists_new does, all in one list: what is left of the cost here is the
 * work and its barriers, the rest is the price of a list */
static bool one_list(const char *name, UINT count, bool tiny) {
    Set s(0, UAV);
    List l(D3D12_COMMAND_LIST_TYPE_DIRECT);
    for (UINT i = 0; i < count; i++) small_list(l.l, s, i, tiny);
    return timed(name, l, s, 1);
}

static bool many_submits(const char *name, UINT count, bool one, bool tiny, bool again) {
    Set s(0, UAV);
    std::vector<List *> ls;
    std::vector<ID3D12CommandList *> cs;
    for (UINT i = 0; i < count; i++) {
        ls.push_back(new List(D3D12_COMMAND_LIST_TYPE_DIRECT));
        cs.push_back(ls[i]->l);
        small_list(ls[i]->l, s, i, tiny);
        CK(ls[i]->l->Close());
    }
    std::vector<double> t, rec;
    for (UINT r = 0; r < ROUNDS + 2; r++) {
        double a = now_ms();
        if (!again && r) for (UINT i = 0; i < count; i++) {
            ls[i]->reset();
            small_list(ls[i]->l, s, i, tiny);
            CK(ls[i]->l->Close());
        }
        double b = now_ms();
        if (one) {
            gq.q->ExecuteCommandLists(count, cs.data());
            CK(gq.q->Signal(gq.f, ++gq.v));
        } else for (auto l : ls) gq.run(l->l);
        gq.wait();
        if (r >= 2) t.push_back(now_ms() - b), rec.push_back(b - a);
    }
    for (auto l : ls) delete l;
    if (!again) report((std::string(name) + "_rec").c_str(), rec, false);
    return report(name, t, black(s, 1));
}

/* draws or dispatches whose sizes the GPU reads from a buffer, a call each, no
 * barriers in between. One call for all with a count buffer is left out: the GPU
 * never finished it on D3DMetal 4.0b4.
 * direct: the same dispatches with their sizes in the list */
static bool many_indirect(const char *name, UINT count, bool compute, bool direct) {
    Set s(0, UAV);
    D3D12_RESOURCE_DESC d = {};
    d.Dimension = D3D12_RESOURCE_DIMENSION_BUFFER;
    d.Width = 256 + count * 16;
    d.Height = d.DepthOrArraySize = d.MipLevels = 1;
    d.SampleDesc.Count = 1;
    d.Layout = D3D12_TEXTURE_LAYOUT_ROW_MAJOR;
    ID3D12Resource *b = committed(d, D3D12_HEAP_TYPE_UPLOAD, D3D12_RESOURCE_STATE_GENERIC_READ);
    UINT *m;
    CK(b->Map(0, NULL, (void **)&m));
    for (UINT i = 0; i < count; i++) {
        UINT *a = m + 64 + i * 4;
        if (compute) a[0] = a[1] = 8, a[2] = 1, a[3] = 0;
        else a[0] = 8 * 8 * 6, a[1] = 1, a[2] = a[3] = 0;
    }
    b->Unmap(0, NULL);
    D3D12_INDIRECT_ARGUMENT_DESC a = {compute ? D3D12_INDIRECT_ARGUMENT_TYPE_DISPATCH : D3D12_INDIRECT_ARGUMENT_TYPE_DRAW};
    D3D12_COMMAND_SIGNATURE_DESC sd = {16, 1, &a, 0};
    ID3D12CommandSignature *sig;
    CK(dev->CreateCommandSignature(&sd, NULL, IID_PPV_ARGS(&sig)));
    bool ok;
    {
        List l(D3D12_COMMAND_LIST_TYPE_DIRECT);
        pass(l.l, s, 0, 64, 1, 0);
        pass(l.l, s, 1, 64, 1, 0);
        if (compute) {
            move(l.l, s.t[0], RT, NPS);
            move(l.l, s.t[1], RT, UA);
            l.l->SetPipelineState(p_cs);
            constants(l.l, true, 1, 1);
            l.l->SetComputeRootDescriptorTable(1, gpu(s.base));
            l.l->SetComputeRootDescriptorTable(2, gpu(s.base + TEX + 1));
            for (UINT i = 0; i < count && !skip; i++) {
                if (direct) l.l->Dispatch(8, 8, 1);
                else l.l->ExecuteIndirect(sig, 1, b, 256 + i * 16, NULL, 0);
            }
            move(l.l, s.t[1], UA, RT);
            move(l.l, s.t[0], NPS, RT);
        } else {
            l.l->SetPipelineState(p_grid);
            constants(l.l, false, 8, 1);
            for (UINT i = 0; i < count && !skip; i++) l.l->ExecuteIndirect(sig, 1, b, 256 + i * 16, NULL, 0);
        }
        ok = timed(name, l, s, 1);
    }
    sig->Release();
    b->Release();
    return ok;
}

/* a vertex-heavy graphics chain and a compute chain on a compute queue of high
 * priority, as AMD's frame generation makes it: one after the other, or at once */
static bool two_queues(const char *name, bool together) {
    Set a(0, PLAIN), b(2 * TEX, UAV);
    List pre(D3D12_COMMAND_LIST_TYPE_DIRECT), g(D3D12_COMMAND_LIST_TYPE_DIRECT), c(D3D12_COMMAND_LIST_TYPE_COMPUTE),
        post(D3D12_COMMAND_LIST_TYPE_DIRECT);
    pass(pre.l, b, 0, 64, 1, 0);
    move(pre.l, b.t[0], RT, NPS);
    for (UINT i = 1; i < TEX; i++) move(pre.l, b.t[i], RT, UA);
    CK(pre.l->Close());
    pass(g.l, a, 0, 64, 1, 0);
    for (UINT i = 1; i < TEX; i++) {
        move(g.l, a.t[i - 1], RT, PS);
        pass(g.l, a, i, 500, 24, 2);
        move(g.l, a.t[i - 1], PS, RT);
    }
    CK(g.l->Close());
    for (UINT i = 1; i < TEX; i++) {
        dispatch(c.l, b, i - 1, i, 16);
        move(c.l, b.t[i], UA, NPS);
    }
    for (UINT i = 1; i < TEX; i++) move(c.l, b.t[i], NPS, UA);
    CK(c.l->Close());
    for (UINT i = 1; i < TEX; i++) move(post.l, b.t[i], UA, RT);
    move(post.l, b.t[0], NPS, RT);
    CK(post.l->Close());
    gq.run(pre.l);
    gq.wait();
    std::vector<double> t;
    for (UINT r = 0; r < ROUNDS + 2; r++) {
        double x = now_ms();
        gq.run(g.l);
        if (!together) gq.wait();
        cq.run(c.l);
        cq.wait();
        gq.wait();
        if (r >= 2) t.push_back(now_ms() - x);
    }
    gq.run(post.l);
    gq.wait();
    bool bad = black(a, TEX - 1);
    return report(name, t, black(b, TEX - 1) || bad);
}

static void setup() {
    IDXGIFactory4 *fac;
    IDXGIAdapter1 *ad;
    DXGI_ADAPTER_DESC1 desc;
    CK(CreateDXGIFactory2(0, IID_PPV_ARGS(&fac)));
    CK(fac->EnumAdapters1(0, &ad));
    CK(ad->GetDesc1(&desc));
    P("adapter %04x:%04x %ls, %ux%u, %u rounds\n", desc.VendorId, desc.DeviceId, desc.Description, W, H, ROUNDS);
    CK(D3D12CreateDevice(ad, D3D_FEATURE_LEVEL_11_0, IID_PPV_ARGS(&dev)));
    gq.make(D3D12_COMMAND_LIST_TYPE_DIRECT, 0);
    cq.make(D3D12_COMMAND_LIST_TYPE_COMPUTE, D3D12_COMMAND_QUEUE_PRIORITY_HIGH);

    D3D12_DESCRIPTOR_RANGE r0 = {D3D12_DESCRIPTOR_RANGE_TYPE_SRV, 1, 0, 0, 0}, r1 = {D3D12_DESCRIPTOR_RANGE_TYPE_UAV, 1, 0, 0, 0};
    D3D12_DESCRIPTOR_RANGE r2 = {D3D12_DESCRIPTOR_RANGE_TYPE_SRV, TEX - 1, 0, 1, 0};
    D3D12_DESCRIPTOR_RANGE r3 = {D3D12_DESCRIPTOR_RANGE_TYPE_SRV, 2, 3, 0, 0}, r4 = {D3D12_DESCRIPTOR_RANGE_TYPE_CBV, 1, 1, 0, 0};
    D3D12_ROOT_PARAMETER p[9] = {};
    p[0].ParameterType = D3D12_ROOT_PARAMETER_TYPE_32BIT_CONSTANTS;
    p[0].Constants.Num32BitValues = 4;
    p[1].DescriptorTable = {1, &r0};
    p[2].DescriptorTable = {1, &r1};
    p[3].DescriptorTable = {1, &r2};
    p[4].ParameterType = p[5].ParameterType = D3D12_ROOT_PARAMETER_TYPE_SRV;
    p[4].Descriptor.ShaderRegister = 1;
    p[5].Descriptor.ShaderRegister = 2;
    p[6].ParameterType = D3D12_ROOT_PARAMETER_TYPE_UAV;
    p[6].Descriptor.ShaderRegister = 1;
    p[7].DescriptorTable = {1, &r3};
    p[8].DescriptorTable = {1, &r4};
    D3D12_STATIC_SAMPLER_DESC sm = {};
    sm.Filter = D3D12_FILTER_MIN_MAG_MIP_LINEAR;
    sm.AddressU = sm.AddressV = sm.AddressW = D3D12_TEXTURE_ADDRESS_MODE_CLAMP;
    sm.MaxLOD = 1000;
    D3D12_ROOT_SIGNATURE_DESC rd = {9, p, 1, &sm, D3D12_ROOT_SIGNATURE_FLAG_NONE};
    ID3DBlob *blob, *err = NULL;
    CK(D3D12SerializeRootSignature(&rd, D3D_ROOT_SIGNATURE_VERSION_1, &blob, &err));
    CK(dev->CreateRootSignature(0, blob->GetBufferPointer(), blob->GetBufferSize(), IID_PPV_ARGS(&rs)));

    D3D12_GRAPHICS_PIPELINE_STATE_DESC g = {};
    g.pRootSignature = rs;
    g.VS = {g_vs_full, sizeof(g_vs_full)};
    g.PS = {g_ps_taps, sizeof(g_ps_taps)};
    g.BlendState.RenderTarget[0].RenderTargetWriteMask = 15;
    g.SampleMask = ~0u;
    g.RasterizerState.FillMode = D3D12_FILL_MODE_SOLID;
    g.RasterizerState.CullMode = D3D12_CULL_MODE_NONE;
    g.RasterizerState.DepthClipEnable = TRUE;
    g.PrimitiveTopologyType = D3D12_PRIMITIVE_TOPOLOGY_TYPE_TRIANGLE;
    g.NumRenderTargets = 1;
    g.RTVFormats[0] = FMT;
    g.DSVFormat = DXGI_FORMAT_D32_FLOAT;
    g.SampleDesc.Count = 1;
    CK(dev->CreateGraphicsPipelineState(&g, IID_PPV_ARGS(&p_full)));
    g.VS = {g_vs_grid, sizeof(g_vs_grid)};
    g.PS = {g_ps_flat, sizeof(g_ps_flat)};
    g.DepthStencilState.DepthEnable = TRUE;
    g.DepthStencilState.DepthWriteMask = D3D12_DEPTH_WRITE_MASK_ALL;
    g.DepthStencilState.DepthFunc = D3D12_COMPARISON_FUNC_LESS;
    CK(dev->CreateGraphicsPipelineState(&g, IID_PPV_ARGS(&p_grid)));
    D3D12_COMPUTE_PIPELINE_STATE_DESC c = {};
    c.pRootSignature = rs;
    c.CS = {g_cs_taps, sizeof(g_cs_taps)};
    CK(dev->CreateComputePipelineState(&c, IID_PPV_ARGS(&p_cs)));
    for (auto &k : kernels) {
        c.CS = {k.code, k.size};
        CK(dev->CreateComputePipelineState(&c, IID_PPV_ARGS(&k.p)));
    }
    D3D12_RESOURCE_DESC bd = {};
    bd.Dimension = D3D12_RESOURCE_DIMENSION_BUFFER;
    bd.Width = 65536 * 16;
    bd.Height = bd.DepthOrArraySize = bd.MipLevels = 1;
    bd.SampleDesc.Count = 1;
    bd.Layout = D3D12_TEXTURE_LAYOUT_ROW_MAJOR;
    buf_rows = committed(bd, D3D12_HEAP_TYPE_DEFAULT, NPS | D3D12_RESOURCE_STATE_VERTEX_AND_CONSTANT_BUFFER);
    bd.Flags = D3D12_RESOURCE_FLAG_ALLOW_UNORDERED_ACCESS;
    buf_sums = committed(bd, D3D12_HEAP_TYPE_DEFAULT, UA);

    D3D12_DESCRIPTOR_HEAP_DESC hd = {D3D12_DESCRIPTOR_HEAP_TYPE_CBV_SRV_UAV, 4 * TEX + 3, D3D12_DESCRIPTOR_HEAP_FLAG_SHADER_VISIBLE};
    CK(dev->CreateDescriptorHeap(&hd, IID_PPV_ARGS(&h_srv)));
    hd = {D3D12_DESCRIPTOR_HEAP_TYPE_RTV, 4 * TEX};
    CK(dev->CreateDescriptorHeap(&hd, IID_PPV_ARGS(&h_rtv)));
    hd = {D3D12_DESCRIPTOR_HEAP_TYPE_DSV, 1};
    CK(dev->CreateDescriptorHeap(&hd, IID_PPV_ARGS(&h_dsv)));
    i_srv = dev->GetDescriptorHandleIncrementSize(D3D12_DESCRIPTOR_HEAP_TYPE_CBV_SRV_UAV);
    i_rtv = dev->GetDescriptorHandleIncrementSize(D3D12_DESCRIPTOR_HEAP_TYPE_RTV);
    D3D12_SHADER_RESOURCE_VIEW_DESC bs = {DXGI_FORMAT_UNKNOWN, D3D12_SRV_DIMENSION_BUFFER, D3D12_DEFAULT_SHADER_4_COMPONENT_MAPPING};
    bs.Buffer.NumElements = 65536;
    bs.Buffer.StructureByteStride = 16;
    dev->CreateShaderResourceView(buf_rows, &bs, cpu(h_srv, 4 * TEX, i_srv));
    bs.Format = DXGI_FORMAT_R32G32B32A32_FLOAT;
    bs.Buffer.StructureByteStride = 0;
    dev->CreateShaderResourceView(buf_rows, &bs, cpu(h_srv, 4 * TEX + 1, i_srv));
    D3D12_CONSTANT_BUFFER_VIEW_DESC bc = {buf_rows->GetGPUVirtualAddress(), 65536};
    dev->CreateConstantBufferView(&bc, cpu(h_srv, 4 * TEX + 2, i_srv));
    dev->CreateDepthStencilView(committed(tex_desc(DXGI_FORMAT_D32_FLOAT, D3D12_RESOURCE_FLAG_ALLOW_DEPTH_STENCIL),
                                          D3D12_HEAP_TYPE_DEFAULT, D3D12_RESOURCE_STATE_DEPTH_WRITE),
                                NULL, h_dsv->GetCPUDescriptorHandleForHeapStart());
}

int main(int argc, char **argv) {
    const char *only = argc > 1 ? argv[1] : "all";
    if (argc > 3) W = atoi(argv[2]), H = atoi(argv[3]);
    if (argc > 4) ROUNDS = std::max(1, atoi(argv[4]));
    const char *e = getenv("PASSBENCH_SKIP");
    skip = e && *e == '1';
    setup();
    bool ok = true;
    int ran = 0;
    auto want = [&](const char *n) { return (!strcmp(only, "all") || !strcmp(only, n)) && ++ran; };
    const D3D12_RESOURCE_STATES ALL = PS | NPS;
    if (want("vertex")) ok &= chain("vertex", PLAIN, 700, 24, 1, PS, false);
    if (want("fill_plain")) ok &= chain("fill_plain", PLAIN, 0, 0, 16, PS, false);
    if (want("fill_uav")) ok &= chain("fill_uav", UAV, 0, 0, 16, PS, false);
    if (want("fill_typeless")) ok &= chain("fill_typeless", TYPELESS, 0, 0, 16, PS, false);
    if (want("mix_ps")) ok &= chain("mix_ps", PLAIN, 500, 24, 16, PS, false);
    if (want("mix_all")) ok &= chain("mix_all", PLAIN, 500, 24, 16, ALL, false);
    if (want("compute_chain")) ok &= chain("compute_chain", UAV, 0, 0, 16, NPS, true);
    if (want("compute_free")) ok &= independent("compute_free", 16);
    if (want("queues_apart")) ok &= two_queues("queues_apart", false);
    if (want("queues_both")) ok &= two_queues("queues_both", true);
    for (auto &k : kernels)
        if (want(k.name)) ok &= kernel(k);
    if (want("empty")) ok &= many_draws("empty", 1);
    if (want("draws")) ok &= many_draws("draws", 4000);
    if (want("draws_new")) ok &= new_draws("draws_new", 4000);
    if (want("passes")) ok &= many_passes("passes", 128);
    if (want("dispatches")) ok &= many_dispatches("dispatches", 1024);
    if (want("one_list")) ok &= one_list("one_list", 128, false);
    if (want("tiny_one_list")) ok &= one_list("tiny_one_list", 128, true);
    for (int f = 0; f < 8; f++) {
        std::string n = std::string(f & 1 ? "tiny_" : "") + (f & 2 ? "lists" : "submits") + (f & 4 ? "_new" : "");
        if (want(n.c_str())) ok &= many_submits(n.c_str(), 128, f & 2, f & 1, !(f & 4));
    }
    if (want("free")) ok &= many_indirect("free", 1024, true, true);
    if (want("indirect")) ok &= many_indirect("indirect", 1024, true, false);
    if (want("indirect_draws")) ok &= many_indirect("indirect_draws", 4000, false, false);
    if (!ran) {
        P("no such case: %s\n", only);
        return 2;
    }
    P("RESULT all %s\n", ok ? "ok" : "FAILED");
    return ok ? 0 : 1;
}
