// The GPU: one Metal device for the whole RHI.
#import <Metal/Metal.h>
#include "rn.h"

RnGpu rn_gpu;
void rn_gpu_init(void) {
    if (rn_gpu.mtl) return;
    { extern void rn_splash_show(void); rn_splash_show(); }
    id<MTLDevice> dev = MTLCreateSystemDefaultDevice();
    if (!dev) { RN_LOG("no Metal device\n"); abort(); }
    snprintf(rn_gpu.name, sizeof rn_gpu.name, "%s", dev.name.UTF8String);
    rn_gpu.working_set = dev.recommendedMaxWorkingSetSize;
#if __MAC_OS_X_VERSION_MAX_ALLOWED >= 260000
    if (@available(macOS 26.0, *)) rn_gpu.metal4 = [dev supportsFamily:MTLGPUFamilyMetal4];
#endif
    rn_gpu.mtl = (void *)CFBridgingRetain(dev);
}
