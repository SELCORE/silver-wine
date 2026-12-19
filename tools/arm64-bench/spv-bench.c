// spv-bench <driver.dylib> <dir of .spv> <threads>: makes a compute pipeline from every file, prints the time.
#include <vulkan/vulkan.h>
#include <dlfcn.h>
#include <dirent.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/resource.h>
#include <time.h>
static PFN_vkGetInstanceProcAddr gipa; static PFN_vkGetDeviceProcAddr gdpa; static VkInstance inst; static VkDevice dev;
static char *files[20000]; static int nf; static atomic_int next, ok, fail, unsup; static uint32_t maxpc;
static double now(void){struct timespec t;clock_gettime(CLOCK_MONOTONIC,&t);return t.tv_sec+t.tv_nsec/1e9;}
static double cpu(void){struct rusage r;getrusage(RUSAGE_SELF,&r);return r.ru_utime.tv_sec+r.ru_utime.tv_usec/1e6+r.ru_stime.tv_sec+r.ru_stime.tv_usec/1e6;}
#define D(n) static PFN_##n n##_;
D(vkCreateShaderModule) D(vkDestroyShaderModule) D(vkCreateDescriptorSetLayout) D(vkCreatePipelineLayout) D(vkCreateComputePipelines) D(vkDestroyPipeline)
typedef struct {int op; uint32_t a,b,c,dim,sampled;} T;
static void one(const char *p)
{
   FILE *f=fopen(p,"rb"); fseek(f,0,SEEK_END); long n=ftell(f); rewind(f); uint32_t *w=malloc(n); fread(w,1,n,f); fclose(f);
   uint32_t bound=w[3]; static _Atomic int why; T *t=calloc(bound,sizeof *t); int *set=malloc(bound*4),*bind=malloc(bound*4); memset(set,255,bound*4); memset(bind,255,bound*4);
   char entry[128]="main"; VkDescriptorSetLayoutBinding b[8][64]; int nb[8]={0}; int bad=0;
   for(long i=5;i<n/4;){ uint32_t op=w[i]&0xffff,l=w[i]>>16; if(!l)break;
      if(op==15) strncpy(entry,(char*)&w[i+3],127);
      if(op==71&&l>3){ if(w[i+2]==34) set[w[i+1]]=w[i+3]; if(w[i+2]==33) bind[w[i+1]]=w[i+3]; }
      if(op==25) t[w[i+1]]=(T){25,0,0,0,w[i+3],w[i+7]};
      if(op==26||op==27||op==30||op==5341) t[w[i+1]].op=op;
      if(op==28||op==29){ t[w[i+1]].op=op; t[w[i+1]].a=w[i+2]; t[w[i+1]].b=op==28?w[i+3]:0; }
      if(op==43) t[w[i+2]]=(T){43,w[i+3]};
      if(op==32){ t[w[i+1]].op=32; t[w[i+1]].a=w[i+3]; }
      if(op==59&&set[w[i+2]]>=0){ uint32_t v=w[i+2],sc=w[i+3],ty=t[w[i+1]].a,cnt=1;
         if(t[ty].op==28){cnt=t[t[ty].b].a;ty=t[ty].a;} else if(t[ty].op==29){cnt=4096;ty=t[ty].a;}
         VkDescriptorType d; if(sc==12)d=VK_DESCRIPTOR_TYPE_STORAGE_BUFFER; else if(sc==2)d=VK_DESCRIPTOR_TYPE_UNIFORM_BUFFER;
         else if(t[ty].op==26)d=VK_DESCRIPTOR_TYPE_SAMPLER; else if(t[ty].op==25)d=t[ty].dim==5?(t[ty].sampled==2?VK_DESCRIPTOR_TYPE_STORAGE_TEXEL_BUFFER:VK_DESCRIPTOR_TYPE_UNIFORM_TEXEL_BUFFER):(t[ty].sampled==2?VK_DESCRIPTOR_TYPE_STORAGE_IMAGE:VK_DESCRIPTOR_TYPE_SAMPLED_IMAGE);
         else {bad=1; if(why++<5)printf("type op %d sc %u\n",t[ty].op,sc); d=VK_DESCRIPTOR_TYPE_SAMPLER;}
         int s=set[v]; if(s>7||nb[s]>63){bad=1;} else { int k; for(k=0;k<nb[s];k++) if((int)b[s][k].binding==bind[v]){ if(b[s][k].descriptorType!=d){ if(d==VK_DESCRIPTOR_TYPE_SAMPLER||b[s][k].descriptorType==VK_DESCRIPTOR_TYPE_SAMPLER) bad=1; else b[s][k].descriptorType=VK_DESCRIPTOR_TYPE_MUTABLE_EXT; } break; }
            if(k==nb[s]) b[s][nb[s]++]=(VkDescriptorSetLayoutBinding){bind[v],d,cnt,VK_SHADER_STAGE_COMPUTE_BIT,NULL}; } }
      i+=l; }
   if(bad){ unsup++; goto out; }
   VkDescriptorSetLayout sl[8]; int ns=0; for(int s=0;s<8;s++) if(nb[s]) ns=s+1;
   for(int s=0;s<ns;s++){ VkDescriptorBindingFlags fl[64]; for(int k=0;k<nb[s];k++) fl[k]=VK_DESCRIPTOR_BINDING_PARTIALLY_BOUND_BIT|VK_DESCRIPTOR_BINDING_UPDATE_AFTER_BIND_BIT;
      static const VkDescriptorType mt[]={VK_DESCRIPTOR_TYPE_SAMPLED_IMAGE,VK_DESCRIPTOR_TYPE_STORAGE_IMAGE,VK_DESCRIPTOR_TYPE_UNIFORM_BUFFER,VK_DESCRIPTOR_TYPE_STORAGE_BUFFER,VK_DESCRIPTOR_TYPE_UNIFORM_TEXEL_BUFFER,VK_DESCRIPTOR_TYPE_STORAGE_TEXEL_BUFFER};
      VkMutableDescriptorTypeListEXT ml[64]; for(int k=0;k<nb[s];k++) ml[k]=b[s][k].descriptorType==VK_DESCRIPTOR_TYPE_MUTABLE_EXT?(VkMutableDescriptorTypeListEXT){6,mt}:(VkMutableDescriptorTypeListEXT){0,NULL};
      VkMutableDescriptorTypeCreateInfoEXT mu={VK_STRUCTURE_TYPE_MUTABLE_DESCRIPTOR_TYPE_CREATE_INFO_EXT,NULL,nb[s],ml};
      VkDescriptorSetLayoutBindingFlagsCreateInfo bf={VK_STRUCTURE_TYPE_DESCRIPTOR_SET_LAYOUT_BINDING_FLAGS_CREATE_INFO,&mu,nb[s],fl};
      VkDescriptorSetLayoutCreateInfo ci={VK_STRUCTURE_TYPE_DESCRIPTOR_SET_LAYOUT_CREATE_INFO,&bf,VK_DESCRIPTOR_SET_LAYOUT_CREATE_UPDATE_AFTER_BIND_POOL_BIT,nb[s],b[s]};
      if(vkCreateDescriptorSetLayout_(dev,&ci,NULL,&sl[s])){fail++;goto out;} }
   VkPushConstantRange pc={VK_SHADER_STAGE_COMPUTE_BIT,0,maxpc}; VkPipelineLayoutCreateInfo pl={VK_STRUCTURE_TYPE_PIPELINE_LAYOUT_CREATE_INFO,NULL,0,ns,sl,1,&pc}; VkPipelineLayout L; vkCreatePipelineLayout_(dev,&pl,NULL,&L);
   VkShaderModuleCreateInfo mi={VK_STRUCTURE_TYPE_SHADER_MODULE_CREATE_INFO,NULL,0,n,w}; VkShaderModule m;
   if(vkCreateShaderModule_(dev,&mi,NULL,&m)){fail++;goto out;}
   VkComputePipelineCreateInfo ci={VK_STRUCTURE_TYPE_COMPUTE_PIPELINE_CREATE_INFO,NULL,0,{VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO,NULL,0,VK_SHADER_STAGE_COMPUTE_BIT,m,entry,NULL},L,0,-1};
   VkPipeline P=0; VkResult r=vkCreateComputePipelines_(dev,VK_NULL_HANDLE,1,&ci,NULL,&P); if(r)fail++;else ok++;
   if(P)vkDestroyPipeline_(dev,P,NULL); vkDestroyShaderModule_(dev,m,NULL);
out: free(w);free(t);free(set);free(bind);
}
static void *work(void *x){ for(int i;(i=next++)<nf;) one(files[i]); return x; }
int main(int c,char **v)
{
   void *h=dlopen(v[1],RTLD_NOW|RTLD_LOCAL); if(!h){puts(dlerror());return 1;} gipa=dlsym(h,"vk_icdGetInstanceProcAddr");
   VkApplicationInfo ai={VK_STRUCTURE_TYPE_APPLICATION_INFO,NULL,"kkb",1,"kkb",1,VK_API_VERSION_1_3}; VkInstanceCreateInfo ii={VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO,NULL,0,&ai};
   if(((PFN_vkCreateInstance)gipa(NULL,"vkCreateInstance"))(&ii,NULL,&inst)) return 2;
#define I(n) ((PFN_##n)gipa(inst,#n))
   uint32_t n=1; VkPhysicalDevice pd; I(vkEnumeratePhysicalDevices)(inst,&n,&pd); VkPhysicalDeviceProperties pr; I(vkGetPhysicalDeviceProperties)(pd,&pr); maxpc=pr.limits.maxPushConstantsSize;
   VkPhysicalDeviceVulkan13Features f3={VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_3_FEATURES}; VkPhysicalDeviceVulkan12Features f2={VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_2_FEATURES,&f3};
   VkPhysicalDeviceVulkan11Features f1={VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_1_FEATURES,&f2}; VkPhysicalDeviceFeatures2 f={VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_FEATURES_2,&f1}; I(vkGetPhysicalDeviceFeatures2)(pd,&f);
   float q=1; VkDeviceQueueCreateInfo qi={VK_STRUCTURE_TYPE_DEVICE_QUEUE_CREATE_INFO,NULL,0,0,1,&q}; VkPhysicalDeviceMutableDescriptorTypeFeaturesEXT fm={VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_MUTABLE_DESCRIPTOR_TYPE_FEATURES_EXT,NULL,1}; f3.pNext=&fm;
   const char *ex[]={"VK_EXT_mutable_descriptor_type"}; VkDeviceCreateInfo di={VK_STRUCTURE_TYPE_DEVICE_CREATE_INFO,&f,0,1,&qi,0,NULL,1,ex};
   VkResult r=I(vkCreateDevice)(pd,&di,NULL,&dev); if(r){printf("device %d\n",r);return 3;} gdpa=I(vkGetDeviceProcAddr);
#define G(n) n##_=(PFN_##n)gdpa(dev,#n);
   G(vkCreateShaderModule) G(vkDestroyShaderModule) G(vkCreateDescriptorSetLayout) G(vkCreatePipelineLayout) G(vkCreateComputePipelines) G(vkDestroyPipeline)
   DIR *d=opendir(v[2]); for(struct dirent *e;(e=readdir(d));) if(strstr(e->d_name,".spv")) asprintf(&files[nf++],"%s/%s",v[2],e->d_name);
   int T_=atoi(v[3]); pthread_t th[64]; pthread_attr_t at; pthread_attr_init(&at); pthread_attr_setstacksize(&at,16<<20);
   double t0=now(),c0=cpu(); for(int i=0;i<T_;i++)pthread_create(&th[i],&at,work,NULL); for(int i=0;i<T_;i++)pthread_join(th[i],NULL);
   double t1=now(),c1=cpu(); printf("%d shaders, ok %d fail %d unsupported %d, %d threads: %.2f s, own cpu %.2f s\n",nf,ok,fail,unsup,T_,t1-t0,c1-c0);
   ((PFN_vkDestroyDevice)gdpa(dev,"vkDestroyDevice"))(dev,NULL); I(vkDestroyInstance)(inst,NULL); printf("with the cache written: %.2f s, own cpu %.2f s\n",now()-t0,cpu()-c0); return 0;
}
