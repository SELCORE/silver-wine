// d3d12-compute.exe <n>: D3D12 without a window: makes n compute pipelines from HLSL, prints how long CreateComputePipelineState took.
#define COBJMACROS
#include <initguid.h>
#include <windows.h>
#include <d3d12.h>
#include <d3dcompiler.h>
#include <stdio.h>
static const char *hlsl="RWStructuredBuffer<float4> o:register(u0); StructuredBuffer<float4> a:register(t0); cbuffer c:register(b0){float4 k;};\n"
"[numthreads(8,8,1)] void main(uint3 id:SV_DispatchThreadID){ float4 v=a[id.x]*K; [unroll] for(int i=0;i<24;i++){ v=sin(v*k.x+i*K)+cos(v.yzwx*k.y); if(v.x>k.z) v=sqrt(abs(v))+a[id.y+i]; } o[id.x]=v; }";
int main(int c,char **v){ int n=atoi(v[1]); HMODULE m=LoadLibraryA("d3d12.dll"),dc=LoadLibraryA("d3dcompiler_47.dll"); ID3D12Device *d; ID3DBlob *rb,*e=0;
 PFN_D3D12_CREATE_DEVICE cd=(PFN_D3D12_CREATE_DEVICE)GetProcAddress(m,"D3D12CreateDevice"); PFN_D3D12_SERIALIZE_ROOT_SIGNATURE sr=(PFN_D3D12_SERIALIZE_ROOT_SIGNATURE)GetProcAddress(m,"D3D12SerializeRootSignature"); pD3DCompile comp=(pD3DCompile)GetProcAddress(dc,"D3DCompile");
 HRESULT h=cd(0,D3D_FEATURE_LEVEL_11_0,&IID_ID3D12Device,(void**)&d); printf("device %08lx\n",h); if(h)return 1;
 D3D12_ROOT_PARAMETER p[3]={{D3D12_ROOT_PARAMETER_TYPE_UAV},{D3D12_ROOT_PARAMETER_TYPE_SRV},{D3D12_ROOT_PARAMETER_TYPE_CBV}}; D3D12_ROOT_SIGNATURE_DESC rd={3,p}; ID3D12RootSignature *rs;
 sr(&rd,D3D_ROOT_SIGNATURE_VERSION_1,&rb,&e); h=ID3D12Device_CreateRootSignature(d,0,ID3D10Blob_GetBufferPointer(rb),ID3D10Blob_GetBufferSize(rb),&IID_ID3D12RootSignature,(void**)&rs); printf("root %08lx\n",h);
 ID3DBlob **b=calloc(n,sizeof *b); for(int i=0;i<n;i++){ char k[32]; sprintf(k,"%d.0",i+3); D3D_SHADER_MACRO mc[2]={{"K",k},{0,0}}; h=comp(hlsl,strlen(hlsl),0,mc,0,"main","cs_5_0",0,0,&b[i],&e); if(h){printf("compile %08lx %s\n",h,e?(char*)ID3D10Blob_GetBufferPointer(e):"");return 1;} }
 LARGE_INTEGER f,a,z; QueryPerformanceFrequency(&f); QueryPerformanceCounter(&a); int ok=0;
 for(int i=0;i<n;i++){ D3D12_COMPUTE_PIPELINE_STATE_DESC pd={rs,{ID3D10Blob_GetBufferPointer(b[i]),ID3D10Blob_GetBufferSize(b[i])}}; ID3D12PipelineState *s; if(!ID3D12Device_CreateComputePipelineState(d,&pd,&IID_ID3D12PipelineState,(void**)&s)){ok++;ID3D12PipelineState_Release(s);} }
 QueryPerformanceCounter(&z); printf("%d of %d pipelines, %.1f ms\n",ok,n,(z.QuadPart-a.QuadPart)*1000.0/f.QuadPart); fflush(stdout); ID3D12Device_Release(d); Sleep(1500); ExitProcess(0); }
