// State objects: samplers, rasterizer, depth-stencil and blend states, vertex declarations. The Null RHI's objects
// are empty shells, so what the engine asked for (the initializer) is kept with each: pipeline states are built from
// it. Samplers and depth-stencil states are Metal objects already.
#import <Metal/Metal.h>
#include <stdlib.h>
#include "rn.h"

static RnRes *keep(uint64_t guest, int kind, void *obj, uint64_t init, size_t n) {
    RnRes *r = rn_res_attach(guest, kind, obj);
    r->data = malloc(n); memcpy(r->data, PTR(init), n); r->size = n;
    return r;
}

// FSamplerStateInitializerRHI (0x1c bytes): Filter, AddressU, AddressV, AddressW (bytes), MipBias, MinMipLevel,
// MaxMipLevel (floats), MaxAnisotropy, BorderColor (FColor as uint32), SamplerComparisonFunction (byte)
static MTLSamplerAddressMode address(unsigned m) {
    return m == 1 ? MTLSamplerAddressModeClampToEdge : m == 2 ? MTLSamplerAddressModeMirrorRepeat
         : m == 3 ? MTLSamplerAddressModeClampToBorderColor : MTLSamplerAddressModeRepeat;
}
static void rhi_CreateSamplerState(CPU *c) {
    uint64_t out = A1, in = A2;
    unsigned filter = rd8(in), aniso = rd32(in + 0x10), border = rd32(in + 0x14);
    float min_mip, max_mip; memcpy(&min_mip, PTR(in + 8), 4); memcpy(&max_mip, PTR(in + 0xc), 4);
    MTLSamplerDescriptor *d = [MTLSamplerDescriptor new];
    // An anisotropic sampler without a count of its own takes r.MaxAnisotropy (D3D12State.cpp, ComputeAnisotropyRT):
    // 8 at the game's settings (RT_RN_ANISOTROPY to change it). Above 1, D3D12 filters both anisotropic kinds linearly.
    static int deflt; if (!deflt) { deflt = getenv("RT_RN_ANISOTROPY") ? atoi(getenv("RT_RN_ANISOTROPY")) : 8; if (deflt < 1) deflt = 1; }
    if (filter >= 3) { if (!aniso) aniso = (unsigned)deflt; if (aniso > 16) aniso = 16; } else aniso = 1;
    BOOL linear = filter == 1 || filter == 2 || filter == 4 || (filter == 3 && aniso > 1);     // SF_Bilinear, SF_Trilinear, SF_AnisotropicLinear
    d.minFilter = d.magFilter = linear ? MTLSamplerMinMagFilterLinear : MTLSamplerMinMagFilterNearest;
    d.mipFilter = filter == 2 || filter == 4 || (filter == 3 && aniso > 1) ? MTLSamplerMipFilterLinear : MTLSamplerMipFilterNearest;
    d.maxAnisotropy = aniso;
    d.sAddressMode = address(rd8(in + 1)); d.tAddressMode = address(rd8(in + 2)); d.rAddressMode = address(rd8(in + 3));
    d.lodMinClamp = min_mip < 0 ? 0 : min_mip; d.lodMaxClamp = max_mip < d.lodMinClamp ? d.lodMinClamp : max_mip;
    d.borderColor = !(border >> 24) ? MTLSamplerBorderColorTransparentBlack
                  : border & 0xffffff ? MTLSamplerBorderColorOpaqueWhite : MTLSamplerBorderColorOpaqueBlack;
    d.compareFunction = rd8(in + 0x18) ? MTLCompareFunctionLess : MTLCompareFunctionNever;   // SCF_Less
    d.supportArgumentBuffers = YES;
    id<MTLSamplerState> s = [(__bridge id<MTLDevice>)rn_gpu.mtl newSamplerStateWithDescriptor:d];
    rn_null_call(c, 7);
    keep(rd64(out), RN_RES_SAMPLER, (void *)CFBridgingRetain(s), in, 0x1c);
    // A sampler state lives for good, as in the D3D12 RHI (its adapter's sampler map holds every one made). A uniform
    // buffer here holds its resources by address only: a texture that made a new sampler for itself would free the old
    // one under the material's cached uniform buffer, and the draw would sample with none (seen as textures clamped
    // to their edge: smeared, in the runtime virtual texture's tiles). One reference more, never given back:
    if (rd64(out)) __atomic_fetch_add((uint32_t *)PTR(rd64(out) + 8), 1, __ATOMIC_SEQ_CST);     // FRHIResource::AtomicFlags
}
// FRasterizerStateInitializerRHI (0x10 bytes): FillMode, CullMode (bytes), DepthBias, SlopeScaleDepthBias (floats),
// DepthClipMode, bAllowMSAA, bEnableLineAA (bytes)
static void rhi_CreateRasterizerState(CPU *c) {
    uint64_t out = A1, in = A2;
    rn_null_call(c, 8);
    keep(rd64(out), RN_RES_RASTERIZER, NULL, in, 0x10);
}
// FDepthStencilStateInitializerRHI (14 bytes): bEnableDepthWrite, DepthTest, then for the front and the back face:
// enable, test, stencil-fail, depth-fail and pass operations; StencilReadMask, StencilWriteMask
static MTLCompareFunction compare(unsigned f) {   // ECompareFunction
    static const MTLCompareFunction m[8] = { MTLCompareFunctionLess, MTLCompareFunctionLessEqual, MTLCompareFunctionGreater,
        MTLCompareFunctionGreaterEqual, MTLCompareFunctionEqual, MTLCompareFunctionNotEqual, MTLCompareFunctionNever, MTLCompareFunctionAlways };
    return m[f & 7];
}
static MTLStencilOperation stencil_op(unsigned o) {   // EStencilOp
    static const MTLStencilOperation m[8] = { MTLStencilOperationKeep, MTLStencilOperationZero, MTLStencilOperationReplace,
        MTLStencilOperationIncrementClamp, MTLStencilOperationDecrementClamp, MTLStencilOperationInvert, MTLStencilOperationIncrementWrap,
        MTLStencilOperationDecrementWrap };
    return m[o & 7];
}
static MTLStencilDescriptor *stencil(uint64_t f, unsigned read, unsigned write) {
    MTLStencilDescriptor *s = [MTLStencilDescriptor new];
    s.stencilCompareFunction = compare(rd8(f + 1)); s.stencilFailureOperation = stencil_op(rd8(f + 2));
    s.depthFailureOperation = stencil_op(rd8(f + 3)); s.depthStencilPassOperation = stencil_op(rd8(f + 4));
    s.readMask = read; s.writeMask = write;
    return s;
}
static void rhi_CreateDepthStencilState(CPU *c) {
    uint64_t out = A1, in = A2;
    MTLDepthStencilDescriptor *d = [MTLDepthStencilDescriptor new];
    d.depthWriteEnabled = rd8(in) != 0; d.depthCompareFunction = compare(rd8(in + 1));
    // D3D uses the front face's operations for both faces when back-face stencil is off
    if (rd8(in + 2)) {
        d.frontFaceStencil = stencil(in + 2, rd8(in + 12), rd8(in + 13));
        d.backFaceStencil = stencil(rd8(in + 7) ? in + 7 : in + 2, rd8(in + 12), rd8(in + 13));
    }
    id<MTLDepthStencilState> s = [(__bridge id<MTLDevice>)rn_gpu.mtl newDepthStencilStateWithDescriptor:d];
    rn_null_call(c, 9);
    keep(rd64(out), RN_RES_DEPTH_STENCIL, (void *)CFBridgingRetain(s), in, 14);
}
// FBlendStateInitializerRHI (58 bytes): eight render targets of ColorBlendOp, ColorSrcBlend, ColorDestBlend,
// AlphaBlendOp, AlphaSrcBlend, AlphaDestBlend, ColorWriteMask (bytes); bUseIndependentRenderTargetBlendStates,
// bUseAlphaToCoverage
static void rhi_CreateBlendState(CPU *c) {
    uint64_t out = A1, in = A2;
    rn_null_call(c, 10);
    keep(rd64(out), RN_RES_BLEND, NULL, in, 58);
}
// FVertexDeclarationElementList: TArray<FVertexElement, TFixedAllocator<17>>: 17 elements of StreamIndex, Offset,
// Type, AttributeIndex (bytes), Stride, bUseInstanceIndex (uint16), then the count at 0x88
static void rhi_CreateVertexDeclaration(CPU *c) {
    uint64_t out = A1, in = A2;
    rn_null_call(c, 11);
    keep(rd64(out), RN_RES_VERTEX_DECL, NULL, in, 0x90);
}

void rn_state_build(void) {
    rn_rhi_set(7, rhi_CreateSamplerState);
    rn_rhi_set(8, rhi_CreateRasterizerState);
    rn_rhi_set(9, rhi_CreateDepthStencilState);
    rn_rhi_set(10, rhi_CreateBlendState);
    rn_rhi_set(11, rhi_CreateVertexDeclaration);
}
