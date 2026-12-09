#include <cuda_runtime.h>
#include <cstdio>
#include <cstdlib>
#include <unistd.h>
#define CUDA(call) do { cudaError_t e=(call); if(e!=cudaSuccess){fprintf(stderr,"%s\n",cudaGetErrorString(e)); return 1;} } while(0)
__global__ void fill(int *p) { int i=blockIdx.x*blockDim.x+threadIdx.x; if(i<4096) p[i]=i*2; }
int main() {
  int *device, host[4096];
  CUDA(cudaMalloc(&device,sizeof(host)));
  for(int n=0;n<300;n++) {
    fill<<<16,256>>>(device);
    CUDA(cudaGetLastError());
    CUDA(cudaDeviceSynchronize());
    if(n==0) {
      CUDA(cudaMemcpy(host,device,sizeof(host),cudaMemcpyDeviceToHost));
      for(int i=0;i<4096;i++) if(host[i]!=i*2) return 2;
      puts("CUDA compute PASS; holding context for overlap check"); fflush(stdout);
    }
    usleep(100000);
  }
  CUDA(cudaFree(device));
  puts("CUDA smoke PASS");
  return 0;
}
