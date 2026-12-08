// usage: shader_test FOLDER [JOBS]: converts every shader dump in FOLDER (RT_RN_DUMP_SHADERS: Unreal's D3D shader
// code, <hash>.<stage>.bin) with Metal Shader Converter and reports how many convert, how long it takes and how big
// the Metal libraries are. A check of the converter against the game's real shaders.
//   cc -O2 tools/shader_test.c -I/usr/local/include -L/usr/local/lib -lmetalirconverter -o build/shader_test
#include <dirent.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <metal_irconverter/metal_irconverter.h>

static char **files; static int nfiles; static const char *dir;
static _Atomic int next, ok, failed; static _Atomic long long in_bytes, out_bytes;
static pthread_mutex_t mu = PTHREAD_MUTEX_INITIALIZER;

static void *worker(void *arg) {
    IRCompiler *comp = IRCompilerCreate();
    IRCompilerSetMinimumGPUFamily(comp, IRGPUFamilyMetal3);
    for (int i; (i = next++) < nfiles;) {
        char path[2048]; snprintf(path, sizeof path, "%s/%s", dir, files[i]);
        FILE *fp = fopen(path, "rb"); if (!fp) continue;
        fseek(fp, 0, SEEK_END); long n = ftell(fp); rewind(fp);
        unsigned char *b = malloc(n); fread(b, 1, n, fp); fclose(fp);
        long o = 0; while (o + 32 <= n && memcmp(b + o, "DXBC", 4)) o++;
        unsigned size; memcpy(&size, b + o + 24, 4);
        IRObject *dxil = IRObjectCreateFromDXIL(b + o, size, IRBytecodeOwnershipNone);
        IRError *err = NULL;
        IRObject *out = IRCompilerAllocCompileAndLink(comp, NULL, dxil, &err);
        if (!out) {
            failed++;
            pthread_mutex_lock(&mu);
            printf("FAILED %s: error %u\n", files[i], err ? IRErrorGetCode(err) : 0);
            pthread_mutex_unlock(&mu);
            if (err) IRErrorDestroy(err);
        } else {
            IRMetalLibBinary *lib = IRMetalLibBinaryCreate();
            if (IRObjectGetMetalLibBinary(out, IRObjectGetMetalIRShaderStage(out), lib)) { ok++; out_bytes += IRMetalLibGetBytecodeSize(lib); }
            else failed++;
            IRMetalLibBinaryDestroy(lib);
            IRObjectDestroy(out);
        }
        in_bytes += size;
        IRObjectDestroy(dxil); free(b);
    }
    IRCompilerDestroy(comp);
    return NULL;
}
int main(int argc, char **argv) {
    dir = argv[1]; int jobs = argc > 2 ? atoi(argv[2]) : 8;
    DIR *d = opendir(dir); struct dirent *e;
    while ((e = readdir(d))) if (strstr(e->d_name, ".bin")) { files = realloc(files, (nfiles + 1) * sizeof *files); files[nfiles++] = strdup(e->d_name); }
    struct timespec t0, t1; clock_gettime(CLOCK_MONOTONIC, &t0);
    pthread_t th[64];
    for (int i = 0; i < jobs; i++) pthread_create(&th[i], NULL, worker, NULL);
    for (int i = 0; i < jobs; i++) pthread_join(th[i], NULL);
    clock_gettime(CLOCK_MONOTONIC, &t1);
    double s = t1.tv_sec - t0.tv_sec + (t1.tv_nsec - t0.tv_nsec) / 1e9;
    printf("%d shaders: %d converted, %d failed; %.1f s with %d threads (%.1f ms of one core each); DXIL %lld MB -> metallib %lld MB\n",
           nfiles, (int)ok, (int)failed, s, jobs, s * jobs * 1000 / nfiles, in_bytes >> 20, out_bytes >> 20);
}
