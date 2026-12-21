// Fault isolation test for scripts/04-smoke.sh (supplementary experiment 1).
// Pod gpu-smoke-1 is the faulter: 20 s of normal small kernels, then one kernel
// that writes through a null pointer. Every other Pod is a neighbor: 60 s of
// small kernel + cudaDeviceSynchronize, stopping at the first CUDA error.
// Both roles always return 0 so 04-smoke.sh keeps every log; judge by log text.
#include <cuda_runtime.h>
#include <cstdio>
#include <cstring>
#include <ctime>
#include <unistd.h>

static void stamp(char *out, size_t len) {
  struct timespec ts;
  clock_gettime(CLOCK_REALTIME, &ts);
  struct tm tm;
  gmtime_r(&ts.tv_sec, &tm);
  char base[32];
  strftime(base, sizeof(base), "%Y-%m-%dT%H:%M:%S", &tm);
  snprintf(out, len, "%s.%03ldZ", base, ts.tv_nsec / 1000000L);
}

static double now_s() {
  struct timespec ts;
  clock_gettime(CLOCK_MONOTONIC, &ts);
  return ts.tv_sec + ts.tv_nsec / 1e9;
}

__global__ void fill(int *p) {
  int i = blockIdx.x * blockDim.x + threadIdx.x;
  if (i < 4096) p[i] = i * 2;
}

__global__ void bad_write(int *p) {
  p[threadIdx.x] = 1;
}

static void report(const char *role, const char *what, cudaError_t e, long iterations) {
  char t[48];
  stamp(t, sizeof(t));
  if (e == cudaSuccess) {
    printf("%s %s %s iterations=%ld\n", role, what, t, iterations);
  } else {
    printf("%s %s %s iterations=%ld err=%s (%s)\n", role, what, t, iterations,
           cudaGetErrorString(e), cudaGetErrorName(e));
  }
  fflush(stdout);
}

static int run_faulter() {
  char t[48];
  int *device = nullptr;
  long n = 0;
  cudaError_t e = cudaMalloc(&device, 4096 * sizeof(int));
  if (e != cudaSuccess) { report("FAULTER", "error-init", e, 0); return 0; }
  stamp(t, sizeof(t));
  printf("FAULTER start %s\n", t);
  fflush(stdout);
  double end = now_s() + 20.0;
  while (now_s() < end) {
    fill<<<16, 256>>>(device);
    e = cudaGetLastError();
    if (e == cudaSuccess) e = cudaDeviceSynchronize();
    if (e != cudaSuccess) { report("FAULTER", "error-before-fault", e, n); return 0; }
    n++;
    usleep(10000);
  }
  report("FAULTER", "normal-phase-done", cudaSuccess, n);
  bad_write<<<1, 32>>>(nullptr);
  cudaError_t launch = cudaGetLastError();
  cudaError_t sync = cudaDeviceSynchronize();
  stamp(t, sizeof(t));
  cudaError_t shown = launch != cudaSuccess ? launch : sync;
  printf("FAULT injected %s err=%s (%s)\n", t, cudaGetErrorString(shown), cudaGetErrorName(shown));
  fflush(stdout);
  return 0;
}

static int run_neighbor() {
  char t[48];
  int *device = nullptr;
  long n = 0;
  cudaError_t e = cudaMalloc(&device, 4096 * sizeof(int));
  if (e != cudaSuccess) { report("NEIGHBOR", "error", e, 0); return 0; }
  stamp(t, sizeof(t));
  printf("NEIGHBOR start %s\n", t);
  fflush(stdout);
  double end = now_s() + 60.0;
  while (now_s() < end) {
    fill<<<16, 256>>>(device);
    e = cudaGetLastError();
    if (e == cudaSuccess) e = cudaDeviceSynchronize();
    if (e != cudaSuccess) { report("NEIGHBOR", "error", e, n); return 0; }
    n++;
    usleep(1000);
  }
  report("NEIGHBOR", "ok", cudaSuccess, n);
  return 0;
}

int main() {
  char host[256] = {0};
  gethostname(host, sizeof(host) - 1);
  printf("POD %s\n", host);
  fflush(stdout);
  if (strcmp(host, "gpu-smoke-1") == 0) return run_faulter();
  return run_neighbor();
}
