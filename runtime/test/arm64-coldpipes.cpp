// arm64-coldpipes.exe [pipelines 200] [threads 8] [seed: time]: what new pipelines cost, and what they do to frames meanwhile.
// Every pipeline is a compute shader with numbers of its own, made from the seed, so no cache of the driver or of macOS has
// seen it. No window. "used": each is made, runs once and has to write the right number. "dropped": each is made and released
// at once, as games do to fill a cache, while this thread goes on with small frames. Exit 0 all right, 1 a wrong result, 2 setup.
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <d3d12.h>
#include <d3dcompiler.h>
#include <algorithm>
#include <atomic>
#include <cstdio>
#include <cstdlib>
#include <ctime>
#include <functional>
#include <string>
#include <thread>
#include <vector>
#define CK(x) do { HRESULT r_ = (x); if (FAILED(r_)) { printf("SETUP %s: %08lx\n", #x, (unsigned long)r_); fflush(stdout); ExitProcess(2); } } while (0)

static ID3D12Device *dev; static ID3D12RootSignature *rs; static ID3D12CommandQueue *queue;
static double now() { static LARGE_INTEGER f; LARGE_INTEGER t; if (!f.QuadPart) QueryPerformanceFrequency(&f); QueryPerformanceCounter(&t); return t.QuadPart * 1e3 / f.QuadPart; }
static D3D12_RESOURCE_BARRIER to(ID3D12Resource *r, D3D12_RESOURCE_STATES a, D3D12_RESOURCE_STATES b) {
    D3D12_RESOURCE_BARRIER x = {}; x.Transition = {r, D3D12_RESOURCE_BARRIER_ALL_SUBRESOURCES, a, b}; return x;
}
static ID3D12Resource *buffer(D3D12_HEAP_TYPE heap, UINT64 size, D3D12_RESOURCE_STATES st, D3D12_RESOURCE_FLAGS fl) {
    D3D12_HEAP_PROPERTIES hp = {}; hp.Type = heap; D3D12_RESOURCE_DESC d = {};
    d.Dimension = D3D12_RESOURCE_DIMENSION_BUFFER; d.Width = size; d.Height = d.DepthOrArraySize = d.MipLevels = 1; d.SampleDesc.Count = 1;
    d.Layout = D3D12_TEXTURE_LAYOUT_ROW_MAJOR; d.Flags = fl; ID3D12Resource *r;
    CK(dev->CreateCommittedResource(&hp, D3D12_HEAP_FLAG_NONE, &d, st, nullptr, IID_PPV_ARGS(&r))); return r;
}
// The same steps on the CPU give the number the shader must write
struct Shader { unsigned a[24], want; ID3DBlob *code; };
static void build(Shader &s, unsigned seed) {
    std::string t = "RWByteAddressBuffer o : register(u0); cbuffer c : register(b0) { uint at, x; };\n[numthreads(1,1,1)] void main() {\n uint v = x;\n";
    unsigned v = 7; char l[160];
    for (int i = 0; i < 24; i++) {
        seed = seed * 1664525u + 1013904223u; s.a[i] = seed >> 3 | 1;
        snprintf(l, sizeof l, " [loop] for (uint i%d = 0; i%d < %uu; i%d++) { v = v * %uu + (v >> %uu); if (v & %uu) v ^= %uu; }\n", i, i, 2 + i % 3, i, s.a[i], 3 + i % 11, 1u << i % 20, s.a[i] >> 2);
        t += l; for (int n = 0; n < 2 + i % 3; n++) { v = v * s.a[i] + (v >> (3 + i % 11)); if (v & 1u << i % 20) v ^= s.a[i] >> 2; }
    }
    t += " o.Store(at * 4, v);\n}\n"; s.want = v; ID3DBlob *err = nullptr;
    HRESULT r = D3DCompile(t.data(), t.size(), nullptr, nullptr, nullptr, "main", "cs_5_0", 0, 0, &s.code, &err);
    if (FAILED(r)) { printf("SETUP compile: %08lx %.300s\n", (unsigned long)r, err ? (char *)err->GetBufferPointer() : ""); ExitProcess(2); }
}
static ID3D12PipelineState *make(const Shader &s) {
    D3D12_COMPUTE_PIPELINE_STATE_DESC d = {}; d.pRootSignature = rs; d.CS = {s.code->GetBufferPointer(), s.code->GetBufferSize()};
    ID3D12PipelineState *p; CK(dev->CreateComputePipelineState(&d, IID_PPV_ARGS(&p))); return p;
}
struct List {
    ID3D12CommandAllocator *al; ID3D12GraphicsCommandList *l; ID3D12Fence *f; UINT64 n = 0; HANDLE e = CreateEventA(nullptr, FALSE, FALSE, nullptr);
    List() { CK(dev->CreateCommandAllocator(D3D12_COMMAND_LIST_TYPE_DIRECT, IID_PPV_ARGS(&al))); CK(dev->CreateCommandList(0, D3D12_COMMAND_LIST_TYPE_DIRECT, al, nullptr, IID_PPV_ARGS(&l))); CK(dev->CreateFence(0, D3D12_FENCE_FLAG_NONE, IID_PPV_ARGS(&f))); }
    void run() { CK(l->Close()); ID3D12CommandList *c = l; queue->ExecuteCommandLists(1, &c); CK(queue->Signal(f, ++n)); CK(f->SetEventOnCompletion(n, e));
        if (WaitForSingleObject(e, 60000)) { printf("HANG\n"); fflush(stdout); ExitProcess(3); } CK(al->Reset()); CK(l->Reset(al, nullptr)); }
};
static void spread(int threads, int n, const std::function<void(int)> &f) {
    std::atomic<int> next{0}; std::vector<std::thread> t;
    for (int i = 0; i < threads; i++) t.emplace_back([&] { for (int k; (k = next++) < n;) f(k); });
    for (auto &x : t) x.join();
}
static ID3D12Resource *out, *back;
static void dispatch(List &c, ID3D12PipelineState *p, unsigned at) {
    c.l->SetComputeRootSignature(rs); c.l->SetPipelineState(p); c.l->SetComputeRootUnorderedAccessView(0, out->GetGPUVirtualAddress());
    unsigned k[2] = {at, 7}; c.l->SetComputeRoot32BitConstants(1, 2, k, 0); c.l->Dispatch(1, 1, 1);
}
int main(int argc, char **argv) {
    int n = argc > 1 ? atoi(argv[1]) : 200, threads = argc > 2 ? atoi(argv[2]) : 8; unsigned seed = argc > 3 ? strtoul(argv[3], nullptr, 0) : (unsigned)time(nullptr);
    CK(D3D12CreateDevice(nullptr, D3D_FEATURE_LEVEL_11_0, IID_PPV_ARGS(&dev)));
    D3D12_COMMAND_QUEUE_DESC qd = {}; CK(dev->CreateCommandQueue(&qd, IID_PPV_ARGS(&queue)));
    D3D12_ROOT_PARAMETER rp[2] = {}; rp[0].ParameterType = D3D12_ROOT_PARAMETER_TYPE_UAV; rp[1].ParameterType = D3D12_ROOT_PARAMETER_TYPE_32BIT_CONSTANTS; rp[1].Constants.Num32BitValues = 2;
    D3D12_ROOT_SIGNATURE_DESC rd = {}; rd.NumParameters = 2; rd.pParameters = rp; ID3DBlob *b, *err;
    CK(D3D12SerializeRootSignature(&rd, D3D_ROOT_SIGNATURE_VERSION_1, &b, &err)); CK(dev->CreateRootSignature(0, b->GetBufferPointer(), b->GetBufferSize(), IID_PPV_ARGS(&rs)));
    out = buffer(D3D12_HEAP_TYPE_DEFAULT, n * 4 + 256, D3D12_RESOURCE_STATE_UNORDERED_ACCESS, D3D12_RESOURCE_FLAG_ALLOW_UNORDERED_ACCESS);
    back = buffer(D3D12_HEAP_TYPE_READBACK, n * 4 + 256, D3D12_RESOURCE_STATE_COPY_DEST, D3D12_RESOURCE_FLAG_NONE);
    std::vector<Shader> s(2 * n + 1); for (size_t i = 0; i < s.size(); i++) build(s[i], seed + (unsigned)i * 7919u);
    List c; printf("seed %u, %d pipelines, %d threads\n", seed, n, threads);

    // used: made on all threads, then each runs once
    std::vector<ID3D12PipelineState *> p(n); std::vector<double> took(n); double t0 = now();
    spread(threads, n, [&](int i) { double a = now(); p[i] = make(s[i]); took[i] = now() - a; });
    double t1 = now(); for (int i = 0; i < n; i++) dispatch(c, p[i], i);
    auto x = to(out, D3D12_RESOURCE_STATE_UNORDERED_ACCESS, D3D12_RESOURCE_STATE_COPY_SOURCE), y = to(out, D3D12_RESOURCE_STATE_COPY_SOURCE, D3D12_RESOURCE_STATE_UNORDERED_ACCESS);
    c.l->ResourceBarrier(1, &x); c.l->CopyBufferRegion(back, 0, out, 0, n * 4); c.l->ResourceBarrier(1, &y); c.run(); double t2 = now();
    unsigned *v; CK(back->Map(0, nullptr, (void **)&v)); int wrong = 0; for (int i = 0; i < n; i++) wrong += v[i] != s[i].want;
    back->Unmap(0, nullptr); std::sort(took.begin(), took.end());
    printf("RESULT used_create %.1f\nRESULT used_create_worst %.1f\nRESULT used_total %.1f\n", t1 - t0, took[n - 1], t2 - t0); fflush(stdout);

    // dropped: frames alone first, then while the others are made and dropped, and for 3 s after that
    ID3D12PipelineState *fp = make(s[2 * n]); auto frame = [&] { double a = now(); volatile unsigned w = 1; while (now() - a < 2) for (int i = 0; i < 1000; i++) w = w * 3 + 1;
        for (int i = 0; i < 64; i++) dispatch(c, fp, n); c.run(); return now() - a; };
    auto show = [](const char *name, std::vector<double> f) { std::sort(f.begin(), f.end()); printf("RESULT %s_frame %.2f\nRESULT %s_frame_p99 %.2f\n", name, f[f.size() / 2], name, f[f.size() * 99 / 100]); fflush(stdout); };
    for (int i = 0; i < 20; i++) frame();
    std::vector<double> alone, busy; for (double a = now(); now() - a < 1500;) alone.push_back(frame()); show("alone", alone);
    std::atomic<bool> done{false}; double d0 = now(), d1 = 0;
    std::thread t([&] { spread(threads, n, [&](int i) { make(s[n + i])->Release(); }); d1 = now(); done = true; });
    while (!done || now() - d1 < 3000) busy.push_back(frame()); t.join(); show("dropped", busy);
    printf("RESULT dropped_create %.1f\n%s: %d of %d wrong\n", d1 - d0, wrong ? "WRONG" : "fine", wrong, n); fflush(stdout);
    for (auto q : p) q->Release(); return wrong ? 1 : 0;
}
