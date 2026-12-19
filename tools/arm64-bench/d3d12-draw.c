// d3d12-draw.exe <n> [gs]: D3D12 without a window: n graphics pipelines (VS+PS, with a GS if a second argument is given), one draw each into a 64x64 texture, read back; prints time and a checksum of all pixels.
#define COBJMACROS
#define WIDL_C_INLINE_WRAPPERS
#include <initguid.h>
#include <windows.h>
#include <d3d12.h>
#include <d3dcompiler.h>
#include <stdio.h>
#define CK(x) do{ HRESULT h_=(x); if(h_){ printf("line %d: %08lx\n",__LINE__,h_); fflush(stdout); ExitProcess(1);} }while(0)
static const char *src="cbuffer c:register(b0){float4 k;}; struct V{float4 p:SV_Position;float2 u:TEXCOORD0;nointerpolation uint i:ID;};\n"
"V vs(uint i:SV_VertexID){ V o; o.u=float2((i<<1)&2,i&2); o.p=float4(o.u*float2(2,-2)+float2(-1,1)+k.xy*0.01*K,0.5,1); o.i=i; return o; }\n"
"float4 ps(V v,bool f:SV_IsFrontFace):SV_Target{ float4 c=float4(v.u,k.zw); [unroll] for(int i=0;i<12;i++){ c=sin(c*K+i)+cos(c.yzwx*(i+1)); if(c.x>k.x) c=c.zwxy*0.5+ddx(v.u.x)*i; } if(c.y<-0.9) discard; return saturate(c*0.5+0.5)*(f?1:0.5); }";
static const char *gsrc="struct V{float4 p:SV_Position;float2 u:TEXCOORD0;nointerpolation uint i:ID;};\n"
"[maxvertexcount(6)] void gs(triangle V v[3],inout TriangleStream<V> o){ for(int k=0;k<2;k++){ for(int j=0;j<3;j++){ V w=v[j]; w.p.xy=w.p.xy*(k?0.4:0.8)+K*0.01*k; w.u+=k; o.Append(w);} o.RestartStrip(); } }";
static const char *cs="RWByteAddressBuffer o:register(u0); cbuffer c:register(b0){float4 k;}; groupshared float g[16];\n[numthreads(16,1,1)] void main(uint3 d:SV_DispatchThreadID,uint l:SV_GroupIndex){ g[l]=sin(d.x*k.x)*K; GroupMemoryBarrierWithGroupSync(); float s=0; for(uint i=0;i<16;i++) s+=g[i]*(i+1); o.Store(d.x*4,asuint(floor(s*1000))); }";
int main(int c,char **v){ int n=atoi(v[1]), useg=c>2; ID3DBlob *gb[512]={0}; HMODULE m=LoadLibraryA("d3d12.dll"),dc=LoadLibraryA("d3dcompiler_47.dll"); ID3D12Device *d; ID3DBlob *rb,*e=0;
 PFN_D3D12_CREATE_DEVICE cd=(void*)GetProcAddress(m,"D3D12CreateDevice"); PFN_D3D12_SERIALIZE_ROOT_SIGNATURE sr=(void*)GetProcAddress(m,"D3D12SerializeRootSignature"); pD3DCompile comp=(void*)GetProcAddress(dc,"D3DCompile");
 CK(cd(0,D3D_FEATURE_LEVEL_11_0,&IID_ID3D12Device,(void**)&d));
 D3D12_ROOT_PARAMETER p[2]={{D3D12_ROOT_PARAMETER_TYPE_32BIT_CONSTANTS},{D3D12_ROOT_PARAMETER_TYPE_UAV}}; p[0].Constants.Num32BitValues=4; D3D12_ROOT_SIGNATURE_DESC rd={2,p}; ID3D12RootSignature *rs;
 CK(sr(&rd,D3D_ROOT_SIGNATURE_VERSION_1,&rb,&e)); CK(ID3D12Device_CreateRootSignature(d,0,ID3D10Blob_GetBufferPointer(rb),ID3D10Blob_GetBufferSize(rb),&IID_ID3D12RootSignature,(void**)&rs));
 ID3DBlob **b=calloc(3*n,sizeof *b); const char *en[3]={"vs","ps","main"},*ta[3]={"vs_5_0","ps_5_0","cs_5_0"};
 for(int i=0;i<3*n;i++){ char k[32]; sprintf(k,"%d.0",i/3+2); D3D_SHADER_MACRO mc[2]={{"K",k},{0,0}}; const char *s=i%3==2?cs:src; if(comp(s,strlen(s),0,mc,0,en[i%3],ta[i%3],0,0,&b[i],&e)){printf("compile %s %s\n",ta[i%3],e?(char*)ID3D10Blob_GetBufferPointer(e):"");return 1;} }
 if(useg) for(int i=0;i<n;i++){ char k[32]; sprintf(k,"%d.0",i+2); D3D_SHADER_MACRO mc[2]={{"K",k},{0,0}}; if(comp(gsrc,strlen(gsrc),0,mc,0,"gs","gs_5_0",0,0,&gb[i],&e)){printf("compile gs %s\n",e?(char*)ID3D10Blob_GetBufferPointer(e):"");return 1;} }
 ID3D12PipelineState **ps=calloc(2*n,sizeof *ps); LARGE_INTEGER f,a,z; QueryPerformanceFrequency(&f); QueryPerformanceCounter(&a);
 for(int i=0;i<n;i++){ D3D12_GRAPHICS_PIPELINE_STATE_DESC g={0}; g.pRootSignature=rs; 
#define BC(x) (D3D12_SHADER_BYTECODE){ID3D10Blob_GetBufferPointer(b[x]),ID3D10Blob_GetBufferSize(b[x])}
  g.VS=BC(3*i); g.PS=BC(3*i+1); if(useg) g.GS=(D3D12_SHADER_BYTECODE){ID3D10Blob_GetBufferPointer(gb[i]),ID3D10Blob_GetBufferSize(gb[i])}; g.SampleMask=~0u; g.RasterizerState.FillMode=D3D12_FILL_MODE_SOLID; g.RasterizerState.CullMode=D3D12_CULL_MODE_NONE; g.RasterizerState.DepthClipEnable=1;
  g.BlendState.RenderTarget[0]=(D3D12_RENDER_TARGET_BLEND_DESC){i&1,0,D3D12_BLEND_SRC_ALPHA,D3D12_BLEND_INV_SRC_ALPHA,D3D12_BLEND_OP_ADD,D3D12_BLEND_ONE,D3D12_BLEND_ZERO,D3D12_BLEND_OP_ADD,0,15};
  g.PrimitiveTopologyType=D3D12_PRIMITIVE_TOPOLOGY_TYPE_TRIANGLE; g.NumRenderTargets=1; g.RTVFormats[0]=DXGI_FORMAT_R8G8B8A8_UNORM; g.SampleDesc.Count=1; CK(ID3D12Device_CreateGraphicsPipelineState(d,&g,&IID_ID3D12PipelineState,(void**)&ps[2*i]));
  D3D12_COMPUTE_PIPELINE_STATE_DESC q={rs,BC(3*i+2)}; CK(ID3D12Device_CreateComputePipelineState(d,&q,&IID_ID3D12PipelineState,(void**)&ps[2*i+1])); }
 QueryPerformanceCounter(&z); double ms=(z.QuadPart-a.QuadPart)*1000.0/f.QuadPart;
 D3D12_HEAP_PROPERTIES hd={D3D12_HEAP_TYPE_DEFAULT},hr={D3D12_HEAP_TYPE_READBACK}; D3D12_RESOURCE_DESC td={D3D12_RESOURCE_DIMENSION_TEXTURE2D,0,64,64,1,1,DXGI_FORMAT_R8G8B8A8_UNORM,{1,0},0,D3D12_RESOURCE_FLAG_ALLOW_RENDER_TARGET};
 D3D12_RESOURCE_DESC bd={D3D12_RESOURCE_DIMENSION_BUFFER,0,0,1,1,1,0,{1,0},D3D12_TEXTURE_LAYOUT_ROW_MAJOR,0}; ID3D12Resource *t,*r,*u; UINT64 per=256*64+4096;
 CK(ID3D12Device_CreateCommittedResource(d,&hd,0,&td,D3D12_RESOURCE_STATE_RENDER_TARGET,0,&IID_ID3D12Resource,(void**)&t)); bd.Width=per*n; CK(ID3D12Device_CreateCommittedResource(d,&hr,0,&bd,D3D12_RESOURCE_STATE_COPY_DEST,0,&IID_ID3D12Resource,(void**)&r));
 bd.Width=4096; bd.Flags=D3D12_RESOURCE_FLAG_ALLOW_UNORDERED_ACCESS; CK(ID3D12Device_CreateCommittedResource(d,&hd,0,&bd,D3D12_RESOURCE_STATE_UNORDERED_ACCESS,0,&IID_ID3D12Resource,(void**)&u));
 D3D12_DESCRIPTOR_HEAP_DESC dh={D3D12_DESCRIPTOR_HEAP_TYPE_RTV,1}; ID3D12DescriptorHeap *H; CK(ID3D12Device_CreateDescriptorHeap(d,&dh,&IID_ID3D12DescriptorHeap,(void**)&H)); D3D12_CPU_DESCRIPTOR_HANDLE rt; rt=ID3D12DescriptorHeap_GetCPUDescriptorHandleForHeapStart(H); ID3D12Device_CreateRenderTargetView(d,t,0,rt);
 ID3D12CommandQueue *Q; D3D12_COMMAND_QUEUE_DESC qd={0}; CK(ID3D12Device_CreateCommandQueue(d,&qd,&IID_ID3D12CommandQueue,(void**)&Q)); ID3D12CommandAllocator *A; CK(ID3D12Device_CreateCommandAllocator(d,0,&IID_ID3D12CommandAllocator,(void**)&A)); ID3D12GraphicsCommandList *l; CK(ID3D12Device_CreateCommandList(d,0,0,A,0,&IID_ID3D12GraphicsCommandList,(void**)&l));
 D3D12_VIEWPORT vp={0,0,64,64,0,1}; D3D12_RECT sc={0,0,64,64}; float clr[4]={.1f,.2f,.3f,1},kk[4]={.3f,.7f,.2f,.9f};
 for(int i=0;i<n;i++){ D3D12_RESOURCE_BARRIER B={D3D12_RESOURCE_BARRIER_TYPE_TRANSITION}; B.Transition.pResource=t; D3D12_RESOURCE_BARRIER U={D3D12_RESOURCE_BARRIER_TYPE_TRANSITION}; U.Transition.pResource=u;
  ID3D12GraphicsCommandList_ClearRenderTargetView(l,rt,clr,0,0); ID3D12GraphicsCommandList_OMSetRenderTargets(l,1,&rt,0,0); ID3D12GraphicsCommandList_RSSetViewports(l,1,&vp); ID3D12GraphicsCommandList_RSSetScissorRects(l,1,&sc); ID3D12GraphicsCommandList_IASetPrimitiveTopology(l,D3D_PRIMITIVE_TOPOLOGY_TRIANGLELIST);
  ID3D12GraphicsCommandList_SetGraphicsRootSignature(l,rs); ID3D12GraphicsCommandList_SetGraphicsRoot32BitConstants(l,0,4,kk,0); ID3D12GraphicsCommandList_SetPipelineState(l,ps[2*i]); ID3D12GraphicsCommandList_DrawInstanced(l,3,1,0,0);
  ID3D12GraphicsCommandList_SetComputeRootSignature(l,rs); ID3D12GraphicsCommandList_SetComputeRoot32BitConstants(l,0,4,kk,0); ID3D12GraphicsCommandList_SetComputeRootUnorderedAccessView(l,1,ID3D12Resource_GetGPUVirtualAddress(u)); ID3D12GraphicsCommandList_SetPipelineState(l,ps[2*i+1]); ID3D12GraphicsCommandList_Dispatch(l,64,1,1);
  B.Transition.StateBefore=D3D12_RESOURCE_STATE_RENDER_TARGET; B.Transition.StateAfter=D3D12_RESOURCE_STATE_COPY_SOURCE; U.Transition.StateBefore=D3D12_RESOURCE_STATE_UNORDERED_ACCESS; U.Transition.StateAfter=D3D12_RESOURCE_STATE_COPY_SOURCE; ID3D12GraphicsCommandList_ResourceBarrier(l,1,&B); ID3D12GraphicsCommandList_ResourceBarrier(l,1,&U);
  D3D12_TEXTURE_COPY_LOCATION D={r,D3D12_TEXTURE_COPY_TYPE_PLACED_FOOTPRINT},Sx={t,D3D12_TEXTURE_COPY_TYPE_SUBRESOURCE_INDEX}; D.PlacedFootprint.Offset=per*i; D.PlacedFootprint.Footprint=(D3D12_SUBRESOURCE_FOOTPRINT){DXGI_FORMAT_R8G8B8A8_UNORM,64,64,1,256};
  ID3D12GraphicsCommandList_CopyTextureRegion(l,&D,0,0,0,&Sx,0); ID3D12GraphicsCommandList_CopyBufferRegion(l,r,per*i+256*64,u,0,4096);
  B.Transition.StateBefore=D3D12_RESOURCE_STATE_COPY_SOURCE; B.Transition.StateAfter=D3D12_RESOURCE_STATE_RENDER_TARGET; U.Transition.StateBefore=D3D12_RESOURCE_STATE_COPY_SOURCE; U.Transition.StateAfter=D3D12_RESOURCE_STATE_UNORDERED_ACCESS; ID3D12GraphicsCommandList_ResourceBarrier(l,1,&B); ID3D12GraphicsCommandList_ResourceBarrier(l,1,&U); }
 CK(ID3D12GraphicsCommandList_Close(l)); ID3D12CommandList *cl=(void*)l; ID3D12CommandQueue_ExecuteCommandLists(Q,1,&cl); ID3D12Fence *F; CK(ID3D12Device_CreateFence(d,0,0,&IID_ID3D12Fence,(void**)&F)); HANDLE ev=CreateEventA(0,0,0,0); ID3D12CommandQueue_Signal(Q,F,1); ID3D12Fence_SetEventOnCompletion(F,1,ev); if(WaitForSingleObject(ev,20000)) puts("GPU TIMEOUT");
 unsigned char *x; CK(ID3D12Resource_Map(r,0,0,(void**)&x)); UINT64 H1=14695981039346656037ull,H2=H1; int plain=0; for(int i=0;i<n;i++){ int same=1; for(int k=0;k<256*64;k++){ H1=(H1^x[per*i+k])*1099511628211ull; if(x[per*i+k]!=x[per*i+(k&3)]) same=0; } plain+=same; for(int k=0;k<4096;k++) H2=(H2^x[per*i+256*64+k])*1099511628211ull; }
 printf("%d pipelines %.1f ms pixels %016llx compute %016llx single-colour pictures %d\n",2*n,ms,H1,H2,plain); fflush(stdout); Sleep(1500); ExitProcess(0); }
