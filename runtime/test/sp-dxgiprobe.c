/* Silver Wine test: prints what DXGI and Direct3D 11 tell a game at start: the adapters, their
 * memory, the outputs, every display mode of the usual back buffer formats, and what a D3D11 device
 * supports. Made to compare DXMT with D3DMetal (the game stops with a division by zero at start on
 * DXMT's Direct3D 11): run it once with each and compare the two outputs. A line that starts with
 * "ZERO" marks a value a game may divide by. It opens no window and changes nothing.
 *   x86_64-w64-mingw32-gcc -O1 -o sp-dxgiprobe.exe sp-dxgiprobe.c -ldxgi -ld3d11 -ldxguid -luuid
 *   wine sp-dxgiprobe.exe */
#define COBJMACROS
#define _WIN32_WINNT 0x0A00
#include <windows.h>
#include <initguid.h>
#include <dxgi1_6.h>
#include <d3d11.h>
#include <stdio.h>

static void modes(IDXGIOutput *out, DXGI_FORMAT format, const char *name)
{
    UINT n = 0, i; DXGI_MODE_DESC *list; HRESULT hr;

    hr = IDXGIOutput_GetDisplayModeList(out, format, 0, &n, NULL);
    printf("  modes %s: hr 0x%08lx, %u\n", name, (unsigned long)hr, n);
    if (FAILED(hr) || !n) { if (!n) printf("ZERO  no modes for %s\n", name); return; }
    if (!(list = calloc(n, sizeof(*list)))) return;
    hr = IDXGIOutput_GetDisplayModeList(out, format, 0, &n, list);
    if (FAILED(hr)) { printf("  modes %s: the list itself failed, hr 0x%08lx\n", name, (unsigned long)hr); n = 0; }
    for (i = 0; i < n; i++)
    {
        printf("    %u x %u, %u/%u Hz, scanline %d, scaling %d\n", list[i].Width, list[i].Height,
               list[i].RefreshRate.Numerator, list[i].RefreshRate.Denominator,
               (int)list[i].ScanlineOrdering, (int)list[i].Scaling);
        if (!list[i].RefreshRate.Denominator || !list[i].RefreshRate.Numerator ||
            list[i].RefreshRate.Numerator < list[i].RefreshRate.Denominator || !list[i].Width || !list[i].Height)
            printf("ZERO  mode %u of %s\n", i, name);
    }
    free(list);
}

static void output(IDXGIOutput *out, UINT index)
{
    DXGI_OUTPUT_DESC d; IDXGIOutput6 *out6; DXGI_MODE_DESC want, got; HRESULT hr;

    if (SUCCEEDED(IDXGIOutput_GetDesc(out, &d)))
    {
        printf(" output %u: %ls, %ld,%ld-%ld,%ld, attached %d, rotation %d\n", index, d.DeviceName,
               d.DesktopCoordinates.left, d.DesktopCoordinates.top, d.DesktopCoordinates.right,
               d.DesktopCoordinates.bottom, d.AttachedToDesktop, (int)d.Rotation);
        if (d.DesktopCoordinates.right <= d.DesktopCoordinates.left || d.DesktopCoordinates.bottom <= d.DesktopCoordinates.top)
            printf("ZERO  empty desktop coordinates\n");
    }
    if (SUCCEEDED(IDXGIOutput_QueryInterface(out, &IID_IDXGIOutput6, (void **)&out6)))
    {
        DXGI_OUTPUT_DESC1 d1;
        if (SUCCEEDED(IDXGIOutput6_GetDesc1(out6, &d1)))
            printf("  desc1: %u bits per color, color space %d, luminance min %g max %g full frame %g\n",
                   d1.BitsPerColor, (int)d1.ColorSpace, d1.MinLuminance, d1.MaxLuminance, d1.MaxFullFrameLuminance);
        IDXGIOutput6_Release(out6);
    }
    else printf("  no IDXGIOutput6\n");
    modes(out, DXGI_FORMAT_R8G8B8A8_UNORM, "R8G8B8A8_UNORM");
    modes(out, DXGI_FORMAT_B8G8R8A8_UNORM, "B8G8R8A8_UNORM");
    modes(out, DXGI_FORMAT_R10G10B10A2_UNORM, "R10G10B10A2_UNORM");
    memset(&want, 0, sizeof(want));   /* what a game asks for when it lets DXGI pick the rate */
    want.Width = GetSystemMetrics(SM_CXSCREEN); want.Height = GetSystemMetrics(SM_CYSCREEN);
    want.Format = DXGI_FORMAT_R8G8B8A8_UNORM;
    memset(&got, 0, sizeof(got));
    hr = IDXGIOutput_FindClosestMatchingMode(out, &want, &got, NULL);
    printf("  closest to %u x %u at any rate: hr 0x%08lx, %u x %u, %u/%u Hz\n", want.Width, want.Height,
           (unsigned long)hr, got.Width, got.Height, got.RefreshRate.Numerator, got.RefreshRate.Denominator);
    if (SUCCEEDED(hr) && (!got.RefreshRate.Denominator || !got.RefreshRate.Numerator)) printf("ZERO  closest mode's rate\n");
}

/* GetData the way Unreal Engine's Direct3D 11 start-up asks: again every 5 ms for at most <ms>. */
static HRESULT get_data(ID3D11DeviceContext *ctx, ID3D11Query *query, void *data, UINT size, DWORD ms, DWORD *took)
{
    DWORD t0 = GetTickCount();
    HRESULT hr;

    while ((hr = ID3D11DeviceContext_GetData(ctx, (ID3D11Asynchronous *)query, data, size, 0)) == S_FALSE &&
           GetTickCount() - t0 < ms) Sleep(5);
    *took = GetTickCount() - t0;
    return hr;
}

/* The GPU clock as Unreal Engine reads it at start: first the frequency from a TIMESTAMP_DISJOINT
 * query (it waits 0.1 s for it and goes on without one), then a few timestamps next to the CPU's
 * clock. A frequency or a timestamp of zero, or an answer that is not there in time, is marked. */
static void gpu_clock(ID3D11Device *dev, ID3D11DeviceContext *ctx)
{
    D3D11_QUERY_DESC disjoint_desc = { D3D11_QUERY_TIMESTAMP_DISJOINT, 0 }, stamp_desc = { D3D11_QUERY_TIMESTAMP, 0 };
    D3D11_QUERY_DATA_TIMESTAMP_DISJOINT freq;
    ID3D11Query *disjoint = NULL, *stamp = NULL;
    UINT64 value, last = 0;
    DWORD took;
    HRESULT hr;
    int i;

    hr = ID3D11Device_CreateQuery(dev, &disjoint_desc, &disjoint);
    printf("  gpu clock: create TIMESTAMP_DISJOINT hr 0x%08lx\n", (unsigned long)hr);
    if (FAILED(hr) || !disjoint) { printf("ZERO  no TIMESTAMP_DISJOINT query\n"); return; }
    hr = ID3D11Device_CreateQuery(dev, &stamp_desc, &stamp);
    printf("  gpu clock: create TIMESTAMP hr 0x%08lx\n", (unsigned long)hr);

    memset(&freq, 0xcc, sizeof(freq));
    ID3D11DeviceContext_Begin(ctx, (ID3D11Asynchronous *)disjoint);
    ID3D11DeviceContext_End(ctx, (ID3D11Asynchronous *)disjoint);
    hr = get_data(ctx, disjoint, &freq, sizeof(freq), 100, &took);
    printf("  gpu clock: frequency query hr 0x%08lx after %lu ms", (unsigned long)hr, (unsigned long)took);
    if (hr == S_OK) printf(", frequency %llu, disjoint %d\n", (unsigned long long)freq.Frequency, (int)freq.Disjoint);
    else printf("\n");
    if (hr != S_OK) printf("ZERO  no GPU clock frequency within 0.1 s (a game is left with 0)\n");
    else if (!freq.Frequency) printf("ZERO  GPU clock frequency\n");

    for (i = 0; stamp && i < 4; i++)
    {
        HRESULT hr2;
        DWORD took2;

        if (i) Sleep(50);
        ID3D11DeviceContext_Begin(ctx, (ID3D11Asynchronous *)disjoint);
        ID3D11DeviceContext_End(ctx, (ID3D11Asynchronous *)stamp);
        ID3D11DeviceContext_End(ctx, (ID3D11Asynchronous *)disjoint);
        ID3D11DeviceContext_Flush(ctx);
        memset(&freq, 0xcc, sizeof(freq));
        value = 0xccccccccccccccccull;
        hr = get_data(ctx, disjoint, &freq, sizeof(freq), 500, &took);
        hr2 = get_data(ctx, stamp, &value, sizeof(value), 500, &took2);
        printf("  gpu clock: stamp %d: disjoint hr 0x%08lx after %lu ms", i, (unsigned long)hr, (unsigned long)took);
        if (hr == S_OK) printf(" (frequency %llu, disjoint %d)", (unsigned long long)freq.Frequency, (int)freq.Disjoint);
        printf(", timestamp hr 0x%08lx after %lu ms", (unsigned long)hr2, (unsigned long)took2);
        if (hr2 == S_OK) printf(", value %llu, %lld since the last one\n", (unsigned long long)value, (long long)(value - last));
        else printf("\n");
        if (hr != S_OK || hr2 != S_OK) printf("ZERO  GPU timestamp %d not there within 0.5 s\n", i);
        else if (!value) printf("ZERO  GPU timestamp %d\n", i);
        else if (i && value == last) printf("ZERO  GPU timestamp %d equals the one 50 ms before\n", i);
        if (hr2 == S_OK) last = value;
    }
    if (stamp) ID3D11Query_Release(stamp);
    ID3D11Query_Release(disjoint);
}

static void device(IDXGIAdapter1 *adapter)
{
    static const D3D_FEATURE_LEVEL levels[] = { D3D_FEATURE_LEVEL_11_1, D3D_FEATURE_LEVEL_11_0 };
    static const DXGI_FORMAT formats[] = { DXGI_FORMAT_R8G8B8A8_UNORM, DXGI_FORMAT_B8G8R8A8_UNORM,
        DXGI_FORMAT_R10G10B10A2_UNORM, DXGI_FORMAT_R16G16B16A16_FLOAT, DXGI_FORMAT_D24_UNORM_S8_UINT,
        DXGI_FORMAT_D32_FLOAT, DXGI_FORMAT_BC7_UNORM, DXGI_FORMAT_R11G11B10_FLOAT };
    ID3D11Device *dev = NULL; ID3D11DeviceContext *ctx = NULL; D3D_FEATURE_LEVEL level = 0;
    D3D11_FEATURE_DATA_THREADING threading; D3D11_FEATURE_DATA_D3D10_X_HARDWARE_OPTIONS hw;
    D3D11_FEATURE_DATA_D3D11_OPTIONS opt; D3D11_FEATURE_DATA_ARCHITECTURE_INFO arch;
    UINT i, samples, quality, support; HRESULT hr;

    hr = D3D11CreateDevice((IDXGIAdapter *)adapter, D3D_DRIVER_TYPE_UNKNOWN, NULL, 0, levels, 2,
                           D3D11_SDK_VERSION, &dev, &level, &ctx);
    printf(" d3d11 device: hr 0x%08lx, feature level 0x%x\n", (unsigned long)hr, (unsigned)level);
    if (FAILED(hr)) return;
    if (SUCCEEDED(ID3D11Device_CheckFeatureSupport(dev, D3D11_FEATURE_THREADING, &threading, sizeof(threading))))
        printf("  threading: concurrent creates %d, command lists %d\n", threading.DriverConcurrentCreates, threading.DriverCommandLists);
    if (SUCCEEDED(ID3D11Device_CheckFeatureSupport(dev, D3D11_FEATURE_D3D10_X_HARDWARE_OPTIONS, &hw, sizeof(hw))))
        printf("  compute shaders on 10.x hardware: %d\n", hw.ComputeShaders_Plus_RawAndStructuredBuffers_Via_Shader_4_x);
    if (SUCCEEDED(ID3D11Device_CheckFeatureSupport(dev, D3D11_FEATURE_D3D11_OPTIONS, &opt, sizeof(opt))))
        printf("  options: logic op %d, uav only forced sample count %d, discard views %d, constant buffer offsetting %d\n",
               opt.OutputMergerLogicOp, opt.UAVOnlyRenderingForcedSampleCount, opt.DiscardAPIsSeenByDriver, opt.ConstantBufferOffsetting);
    if (SUCCEEDED(ID3D11Device_CheckFeatureSupport(dev, D3D11_FEATURE_ARCHITECTURE_INFO, &arch, sizeof(arch))))
        printf("  tile based deferred renderer: %d\n", arch.TileBasedDeferredRenderer);
    for (i = 0; i < sizeof(formats) / sizeof(formats[0]); i++)
    {
        support = 0;
        hr = ID3D11Device_CheckFormatSupport(dev, formats[i], &support);
        printf("  format %d: hr 0x%08lx, support 0x%08x, msaa quality levels", (int)formats[i], (unsigned long)hr, support);
        for (samples = 1; samples <= 8; samples *= 2)
        {
            quality = 0;
            ID3D11Device_CheckMultisampleQualityLevels(dev, formats[i], samples, &quality);
            printf(" %ux:%u", samples, quality);
        }
        printf("\n");
    }
    gpu_clock(dev, ctx);
    ID3D11DeviceContext_Release(ctx);
    ID3D11Device_Release(dev);
}

int main(void)
{
    IDXGIFactory1 *factory; IDXGIAdapter1 *adapter; IDXGIAdapter3 *adapter3; IDXGIOutput *out;
    DXGI_ADAPTER_DESC1 d; DXGI_QUERY_VIDEO_MEMORY_INFO mem; LARGE_INTEGER umd; UINT a, o; HRESULT hr;
    DEVMODEW dm; MEMORYSTATUSEX ms;

    setvbuf(stdout, NULL, _IONBF, 0);
    hr = CreateDXGIFactory1(&IID_IDXGIFactory1, (void **)&factory);
    printf("factory: hr 0x%08lx\n", (unsigned long)hr);
    if (FAILED(hr)) return 1;
    memset(&dm, 0, sizeof(dm)); dm.dmSize = sizeof(dm);
    if (EnumDisplaySettingsW(NULL, ENUM_CURRENT_SETTINGS, &dm))
        printf("current mode: %lu x %lu @ %lu Hz, %lu bpp\n", dm.dmPelsWidth, dm.dmPelsHeight, dm.dmDisplayFrequency, dm.dmBitsPerPel);
    ms.dwLength = sizeof(ms);
    if (GlobalMemoryStatusEx(&ms)) printf("physical memory: %llu MB\n", (unsigned long long)(ms.ullTotalPhys >> 20));
    for (a = 0; IDXGIFactory1_EnumAdapters1(factory, a, &adapter) == S_OK; a++)
    {
        if (FAILED(IDXGIAdapter1_GetDesc1(adapter, &d)))
        {
            printf("adapter %u: no description\n", a);
            IDXGIAdapter1_Release(adapter);
            continue;
        }
        printf("adapter %u: %ls, vendor 0x%04x, device 0x%04x, subsys 0x%08x, revision %u, flags 0x%x\n", a,
               d.Description, d.VendorId, d.DeviceId, d.SubSysId, d.Revision, d.Flags);
        printf(" memory: dedicated video %llu MB, dedicated system %llu MB, shared system %llu MB\n",
               (unsigned long long)(d.DedicatedVideoMemory >> 20), (unsigned long long)(d.DedicatedSystemMemory >> 20),
               (unsigned long long)(d.SharedSystemMemory >> 20));
        if (!d.DedicatedVideoMemory) printf("ZERO  dedicated video memory\n");
        if (!d.SharedSystemMemory) printf("ZERO  shared system memory\n");
        if (!d.DeviceId) printf("ZERO  device id\n");
        if (SUCCEEDED(IDXGIAdapter1_QueryInterface(adapter, &IID_IDXGIAdapter3, (void **)&adapter3)))
        {
            memset(&mem, 0, sizeof(mem));
            hr = IDXGIAdapter3_QueryVideoMemoryInfo(adapter3, 0, DXGI_MEMORY_SEGMENT_GROUP_LOCAL, &mem);
            printf(" local video memory: hr 0x%08lx, budget %llu MB, usage %llu MB, available for reservation %llu MB\n",
                   (unsigned long)hr, (unsigned long long)(mem.Budget >> 20), (unsigned long long)(mem.CurrentUsage >> 20),
                   (unsigned long long)(mem.AvailableForReservation >> 20));
            if (SUCCEEDED(hr) && !mem.Budget) printf("ZERO  local video memory budget\n");
            if (SUCCEEDED(hr) && !mem.AvailableForReservation) printf("ZERO  local video memory available for reservation\n");
            memset(&mem, 0, sizeof(mem));
            hr = IDXGIAdapter3_QueryVideoMemoryInfo(adapter3, 0, DXGI_MEMORY_SEGMENT_GROUP_NON_LOCAL, &mem);
            printf(" non-local video memory: hr 0x%08lx, budget %llu MB\n", (unsigned long)hr, (unsigned long long)(mem.Budget >> 20));
            IDXGIAdapter3_Release(adapter3);
        }
        else printf(" no IDXGIAdapter3\n");
        umd.QuadPart = 0;
        hr = IDXGIAdapter1_CheckInterfaceSupport(adapter, &IID_ID3D10Device, &umd);
        printf(" driver version: hr 0x%08lx, %u.%u.%u.%u\n", (unsigned long)hr, HIWORD(umd.HighPart), LOWORD(umd.HighPart),
               HIWORD(umd.LowPart), LOWORD(umd.LowPart));
        for (o = 0; IDXGIAdapter1_EnumOutputs(adapter, o, &out) == S_OK; o++) { output(out, o); IDXGIOutput_Release(out); }
        if (!o) printf(" no outputs\n");
        if (!(d.Flags & DXGI_ADAPTER_FLAG_SOFTWARE)) device(adapter);
        IDXGIAdapter1_Release(adapter);
    }
    if (!a) printf("no adapters\n");
    IDXGIFactory1_Release(factory);
    return 0;
}
