#include <cuda_runtime.h>
#include <cstdio>
// Allocate 256 MiB chunks until cudaMalloc fails, to show the per-client memory cap.
int main() {
  const size_t chunk = 256ull << 20;
  void *blocks[256];
  int n = 0;
  size_t free_b, total_b;
  if (cudaMemGetInfo(&free_b, &total_b) != cudaSuccess) { puts("cudaMemGetInfo failed"); return 1; }
  printf("cudaMemGetInfo free=%zu MiB total=%zu MiB\n", free_b >> 20, total_b >> 20);
  while (n < 256 && cudaMalloc(&blocks[n], chunk) == cudaSuccess) n++;
  cudaGetLastError();
  printf("MEMLIMIT allocated=%zu MiB in %d chunks\n", (n * chunk) >> 20, n);
  for (int i = 0; i < n; i++) cudaFree(blocks[i]);
  puts("CUDA smoke PASS");
  return 0;
}
