// Uniform buffers and views.
//
// A uniform buffer is constants (an MTLBuffer) and a resource table: the textures, views and samplers its layout
// names, read out of the contents the engine passes. A shader's resource table (rn_shader.m) then says which of
// them go to which of its registers (rn_draw.m).
#import <Metal/Metal.h>
#include <stdlib.h>
#include <stdatomic.h>
#include "rn.h"

// FRHIUniformBufferLayout after FRHIResource (0x10 bytes in this class, read from live objects): FString Name, TArray Resources (FRHIUniformBufferResource:
// uint16 MemberOffset, uint8 MemberType), five more arrays, uint32 Hash, uint32 ConstantBufferSize
enum { UBL_NAME = 0x10, UBL_RESOURCES = 0x20, UBL_HASH = 0x80, UBL_CONSTANT_SIZE = 0x84, UBL_STATIC_SLOT = 0x8a };
enum { UBMT_TEXTURE = 5, UBMT_SRV, UBMT_UAV, UBMT_SAMPLER, UBMT_RDG_TEXTURE, UBMT_RDG_TEXTURE_ACCESS, UBMT_RDG_TEXTURE_ACCESS_ARRAY,
       UBMT_RDG_TEXTURE_SRV, UBMT_RDG_TEXTURE_UAV, UBMT_RDG_BUFFER_ACCESS, UBMT_RDG_BUFFER_ACCESS_ARRAY, UBMT_RDG_BUFFER_SRV,
       UBMT_RDG_BUFFER_UAV, UBMT_RDG_UNIFORM_BUFFER };
enum { RDG_RESOURCE_RHI = 0x10 };   // FRDGResource: vtable, Name, ResourceRHI

static _Atomic uint64_t nubs, nupdates, nrdg, nrdg_known;
void rn_uniform_stats(uint64_t s[4]) { s[0] = nubs; s[1] = nupdates; s[2] = nrdg; s[3] = nrdg_known; }

// layout hash -> static slot, for the layouts that have one: shaders name their uniform buffers' layouts by hash
static _Atomic uint64_t statics[512];
static void static_note(uint32_t hash, unsigned slot) {
    uint64_t v = (uint64_t)hash << 8 | slot | 1ull << 40;
    for (unsigned i = hash % 512, n = 0; n < 512; i = (i + 1) % 512, n++) {
        uint64_t cur = statics[i];
        if (cur == v) return;
        if (!cur && atomic_compare_exchange_strong(&statics[i], &cur, v)) return;
        if (cur == v) return;
    }
}
unsigned rn_static_slot(uint32_t hash) {
    for (unsigned i = hash % 512, n = 0; n < 512; i = (i + 1) % 512, n++) {
        uint64_t cur = statics[i];
        if (!cur) break;
        if ((uint32_t)(cur >> 8) == hash) return cur & 0xff;
    }
    return 255;
}
// reads constants and resource table out of the engine's contents
static void fill(RnRes *r, uint64_t layout, uint64_t contents) {
    RnUB *u = r->data;
    uint32_t size = rd32(layout + UBL_CONSTANT_SIZE);
    if (size) {
        // fresh memory each time: draws already encoded this frame still read the old contents
        id<MTLBuffer> b = [(__bridge id<MTLDevice>)rn_gpu.mtl newBufferWithBytes:PTR(contents) length:size options:MTLResourceStorageModeShared];
        rn_track((__bridge void *)b, 2);
        if (r->obj) rn_keep_until_frame_end(r->obj);
        r->obj = (void *)CFBridgingRetain(b);
    }
    uint64_t res = rd64(layout + UBL_RESOURCES);
    for (uint32_t i = 0; i < u->nres; i++) {
        unsigned off = rd16(res + 4 * i), type = rd8(res + 4 * i + 2);
        uint64_t p = rd64(contents + off);
        if (type >= UBMT_RDG_TEXTURE && type <= UBMT_RDG_BUFFER_UAV) {   // an FRDGResource: its RHI object
            p = p ? rd64(p + RDG_RESOURCE_RHI) : 0;
            if (p) { nrdg++; if (rn_res_find(p)) nrdg_known++; }
        }
        else if (type < UBMT_TEXTURE || type > UBMT_SAMPLER) p = 0;
        u->res[i] = p;
    }
}
// FUniformBufferRHIRef RHICreateUniformBuffer(const void *Contents, const FRHIUniformBufferLayout *Layout,
//                                             EUniformBufferUsage, EUniformBufferValidation)
static void rhi_CreateUniformBuffer(CPU *c) {
    uint64_t out = A1, contents = A2, layout = A3;
    rn_null_call(c, 37);
    uint32_t n = rd32(layout + UBL_RESOURCES + 8);
    static _Atomic int probe;
    if (probe++ < 6) {
        char name[64] = ""; uint64_t np = rd64(layout + UBL_NAME); uint32_t nl = rd32(layout + UBL_NAME + 8);
        for (uint32_t i = 0; np && i < nl && i < 63; i++) name[i] = (char)rd16(np + 2 * i);
        RN_LOG("uniform buffer layout \"%s\": %u resources, %u bytes of constants\n", name, n, rd32(layout + UBL_CONSTANT_SIZE));
    }
    RnRes *r = rn_res_attach(rd64(out), RN_RES_UNIFORM, NULL);
    RnUB *u = calloc(1, sizeof *u + 8 * (size_t)n);
    u->nres = n; u->layout = layout; u->static_slot = rd8(layout + UBL_STATIC_SLOT); r->data = u;
    if (u->static_slot != 255) static_note(rd32(layout + UBL_HASH), u->static_slot);
    if (contents) fill(r, layout, contents);
    nubs++;
}
// void RHIUpdateUniformBuffer(FRHICommandListBase &, FRHIUniformBuffer *, const void *Contents)
static void rhi_UpdateUniformBuffer(CPU *c) {
    RnRes *r = rn_res_find(A2);
    if (r && r->kind == RN_RES_UNIFORM) { fill(r, ((RnUB *)r->data)->layout, A3); nupdates++; }
}

// ---- views ----
// FRHITextureSRVCreateInfo: Format, MipLevel, NumMipLevels, SRGBOverride (bytes), FirstArraySlice, NumArraySlices (uint16)
// FShaderResourceViewRHIRef RHICreateShaderResourceView(FRHITexture *, const FRHITextureSRVCreateInfo &)
static void rhi_CreateTextureSRV(CPU *c) {
    uint64_t out = A1, tex = A2, info = A3;
    RnRes *t = rn_res_find(tex);
    id<MTLTexture> view = nil;
    if (t && t->kind == RN_RES_TEXTURE && t->obj) {
        id<MTLTexture> mt = (__bridge id<MTLTexture>)t->obj;
        unsigned fmt = rd8(info), mip = rd8(info + 1), nmips = rd8(info + 2), srgb = rd8(info + 3), first = rd16(info + 4), nslices = rd16(info + 6);
        MTLPixelFormat pf = mt.pixelFormat;
        if (fmt && fmt != t->format) { MTLPixelFormat o = (MTLPixelFormat)rn_metal_format(fmt, 0); if (o) pf = o; }
        if (pf == MTLPixelFormatDepth32Float_Stencil8 && fmt && fmt != t->format) pf = MTLPixelFormatX32_Stencil8;   // PF_X24_G8: the stencil plane
        (void)srgb;
        NSUInteger levels = mt.mipmapLevelCount, faces = mt.textureType == MTLTextureTypeCube || mt.textureType == MTLTextureTypeCubeArray ? 6 : 1,
                   slices = mt.arrayLength * faces;
        if (mip >= levels) mip = 0;
        if (!nmips || mip + nmips > levels) nmips = (unsigned)(levels - mip);
        NSRange sl = NSMakeRange(0, slices);
        if (nslices && mt.arrayLength > 1 && (first + nslices) * faces <= slices) sl = NSMakeRange(first * faces, nslices * faces);
        if (mt.textureType == MTLTextureType2DMultisample || mt.textureType == MTLTextureType3D) view = mt;   // no sub-views of these
        // D3D's view of the stencil plane (X24_TYPELESS_G8_UINT) has the stencil in green, and the engine's shaders read
        // .g (STENCIL_COMPONENT_SWIZZLE); Metal's has it in red. Without this CopyStencilToLightingChannels read 0
        // everywhere: every pixel in lighting channel 0 only, so lights of the other channels (the ones on characters) lit nothing.
        else if (pf == MTLPixelFormatX32_Stencil8)
            view = [mt newTextureViewWithPixelFormat:pf textureType:mt.textureType levels:NSMakeRange(mip, nmips) slices:sl
                                             swizzle:MTLTextureSwizzleChannelsMake(MTLTextureSwizzleRed, MTLTextureSwizzleRed, MTLTextureSwizzleZero, MTLTextureSwizzleZero)];
        else view = [mt newTextureViewWithPixelFormat:pf textureType:mt.textureType levels:NSMakeRange(mip, nmips) slices:sl];
        if (!view) view = mt;
    }
    rn_null_call(c, 53);
    if (view) rn_res_attach(rd64(out), RN_RES_SRV, (void *)CFBridgingRetain(view));
}
// a buffer view: the buffer, a range of it, and for typed buffers (Buffer<float4>...) the element format
static void buffer_view(uint64_t guest, int kind, uint64_t buffer, uint32_t offset, unsigned format) {
    RnRes *r = rn_res_attach(guest, kind, NULL);
    RnBufferView *v = calloc(1, sizeof *v);
    // A view of an index buffer made without a format reads its indices (D3D12View.cpp: R16_UINT or R32_UINT by the
    // buffer's stride). The skin cache's tangent pass reads triangles that way.
    if (!format && kind == RN_RES_SRV_BUFFER && (rd32(buffer + 0x28) & 1u << 15)) format = rd32(buffer + 0x24) == 2 ? 32 : 28;   // BUF_IndexBuffer; PF_R16_UINT, PF_R32_UINT
    v->buffer = buffer; v->offset = offset; v->format = format;
    r->data = v;
}
// FShaderResourceViewRHIRef RHICreateShaderResourceView(const FShaderResourceViewInitializer &): Buffer,
// StartOffsetBytes, NumElements, Format
static void rhi_CreateBufferSRV_Init(CPU *c) {
    uint64_t out = A1, init = A2, buffer = rd64(init); uint32_t off = rd32(init + 8); unsigned fmt = rd8(init + 0x10);
    rn_null_call(c, 54);
    if (buffer) buffer_view(rd64(out), RN_RES_SRV_BUFFER, buffer, off, fmt);
}
// FShaderResourceViewRHIRef RHICreateShaderResourceView(FRHIBuffer *, uint32 Stride, uint8 Format)
static void rhi_CreateBufferSRV_Format(CPU *c) {
    uint64_t out = A1, buffer = A2; unsigned fmt = (uint8_t)AN(4);
    rn_null_call(c, 55);
    if (buffer) buffer_view(rd64(out), RN_RES_SRV_BUFFER, buffer, 0, fmt);
}
// FShaderResourceViewRHIRef RHICreateShaderResourceView(FRHIBuffer *)
static void rhi_CreateBufferSRV(CPU *c) {
    uint64_t out = A1, buffer = A2;
    rn_null_call(c, 56);
    if (buffer) buffer_view(rd64(out), RN_RES_SRV_BUFFER, buffer, 0, 0);
}

// ---- unordered access views ----
static void texture_uav(CPU *c, int slot, uint64_t out, uint64_t tex, unsigned mip, unsigned fmt, unsigned first, unsigned nslices) {
    RnRes *t = rn_res_find(tex);
    id<MTLTexture> view = nil;
    if (t && t->kind == RN_RES_TEXTURE && t->obj) {
        id<MTLTexture> mt = (__bridge id<MTLTexture>)t->obj;
        MTLPixelFormat pf = mt.pixelFormat;
        if (fmt && fmt != t->format) { MTLPixelFormat o = (MTLPixelFormat)rn_metal_format(fmt, 0); if (o) pf = o; }
        NSUInteger faces = mt.textureType == MTLTextureTypeCube || mt.textureType == MTLTextureTypeCubeArray ? 6 : 1, slices = mt.arrayLength * faces;
        if (mip >= mt.mipmapLevelCount) mip = 0;
        NSRange sl = NSMakeRange(0, mt.textureType == MTLTextureType3D ? 1 : slices);
        MTLTextureType type = mt.textureType;
        if (faces == 6) type = MTLTextureType2DArray;       // written as an array of faces
        if (nslices && first + nslices <= slices && mt.textureType != MTLTextureType3D) sl = NSMakeRange(first, nslices);
        if (mip == 0 && pf == mt.pixelFormat && type == mt.textureType && sl.length == slices) view = mt;
        else view = [mt newTextureViewWithPixelFormat:pf textureType:type levels:NSMakeRange(mip, 1) slices:sl];
        if (!view) view = mt;
    }
    rn_null_call(c, slot);
    if (view) rn_res_attach(rd64(out), RN_RES_UAV, (void *)CFBridgingRetain(view));
}
// (FRHITexture *, uint32 MipLevel, uint8 Format, uint16 FirstArraySlice, uint16 NumArraySlices)
static void rhi_CreateTextureUAV_FormatSlices(CPU *c) { texture_uav(c, 48, A1, A2, (uint32_t)A3, (uint8_t)AN(4), (uint16_t)AN(5), (uint16_t)AN(6)); }
// (FRHITexture *, uint32 MipLevel, uint8 Format)
static void rhi_CreateTextureUAV_Format(CPU *c) { texture_uav(c, 49, A1, A2, (uint32_t)A3, (uint8_t)AN(4), 0, 0); }
// (FRHITexture *, uint32 MipLevel, uint16 FirstArraySlice, uint16 NumArraySlices)
static void rhi_CreateTextureUAV_Slices(CPU *c) { texture_uav(c, 50, A1, A2, (uint32_t)A3, 0, (uint16_t)AN(4), (uint16_t)AN(5)); }
// (FRHITexture *, uint32 MipLevel)
static void rhi_CreateTextureUAV(CPU *c) { texture_uav(c, 51, A1, A2, (uint32_t)A3, 0, 0, 0); }
// (FRHIBuffer *, uint8 Format)
static void rhi_CreateBufferUAV_Format(CPU *c) {
    uint64_t out = A1, buffer = A2; unsigned fmt = (uint8_t)A3;
    rn_null_call(c, 47);
    if (buffer) buffer_view(rd64(out), RN_RES_UAV_BUFFER, buffer, 0, fmt);
}
// (FRHIBuffer *, bool bUseUAVCounter, bool bAppendBuffer)
static void rhi_CreateBufferUAV(CPU *c) {
    uint64_t out = A1, buffer = A2;
    rn_null_call(c, 52);
    if (buffer) buffer_view(rd64(out), RN_RES_UAV_BUFFER, buffer, 0, 0);
}

void rn_uniform_build(void) {
    rn_rhi_set(47, rhi_CreateBufferUAV_Format); rn_rhi_set(52, rhi_CreateBufferUAV);
    rn_rhi_set(48, rhi_CreateTextureUAV_FormatSlices); rn_rhi_set(49, rhi_CreateTextureUAV_Format);
    rn_rhi_set(50, rhi_CreateTextureUAV_Slices); rn_rhi_set(51, rhi_CreateTextureUAV);
    rn_rhi_set(37, rhi_CreateUniformBuffer);
    rn_rhi_set(38, rhi_UpdateUniformBuffer);
    rn_rhi_set(53, rhi_CreateTextureSRV);
    rn_rhi_set(54, rhi_CreateBufferSRV_Init);
    rn_rhi_set(55, rhi_CreateBufferSRV_Format);
    rn_rhi_set(56, rhi_CreateBufferSRV);
}
