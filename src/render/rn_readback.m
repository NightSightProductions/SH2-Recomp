// Staging buffers: how the engine reads GPU buffers back (the exposure the eye adaptation settled on, among others).
// RHICopyToStagingBuffer copies a range of a buffer; the engine locks the staging buffer once its fence has passed.
#import <Metal/Metal.h>
#include "rn.h"

static _Atomic uint64_t ncopies, nlocks, nwaits;
void rn_readback_stats(uint64_t s[2]) { s[0] = ncopies; s[1] = nwaits; }
static _Atomic uint64_t q_none[3];      // query fetches answered "no result": not ended yet (not waiting, waiting), not run yet and not waiting
void rn_query_none(uint64_t s[3]) { for (int i = 0; i < 3; i++) s[i] = q_none[i]; }

// FStagingBufferRHIRef RHICreateStagingBuffer()
static void rhi_CreateStagingBuffer(CPU *c) {
    uint64_t out = A1;
    rn_null_call(c, 26);
    if (rd64(out)) rn_res_attach(rd64(out), RN_RES_STAGING, NULL);
}
// void RHICopyToStagingBuffer(FRHIBuffer *Source, FRHIStagingBuffer *Destination, uint32 Offset, uint32 NumBytes): as
// D3D12's, the range lands at the start of the staging buffer
static void ctx_CopyToStagingBuffer(CPU *c) {
    RnRes *sr = rn_res_find(A1), *dr = rn_res_find(A2); uint32_t off = (uint32_t)A3, n = (uint32_t)AN(4);
    if (!sr || sr->kind != RN_RES_BUFFER || !sr->obj || !dr || dr->kind != RN_RES_STAGING || !n) return;
    id<MTLBuffer> sb = (__bridge id<MTLBuffer>)sr->obj;
    if ((uint64_t)off + n > sb.length) return;
    if (!dr->obj || ((__bridge id<MTLBuffer>)dr->obj).length < n) {
        if (dr->obj) rn_keep_until_frame_end(dr->obj);
        dr->obj = (void *)CFBridgingRetain([(__bridge id<MTLDevice>)rn_gpu.mtl newBufferWithLength:n options:MTLResourceStorageModeShared]);
        rn_track(dr->obj, 5);
    }
    rn_blit_buffer(sb, off, (__bridge id<MTLBuffer>)dr->obj, 0, n);
    dr->size = rn_cmd_seq();        // (a staging buffer's size field: the command buffer its copy is in)
    ncopies++;
}
// void *RHILockStagingBuffer(FRHIStagingBuffer *, FRHIGPUFence *, uint32 Offset, uint32 SizeRHI)
static void rhi_LockStagingBuffer(CPU *c) {
    RnRes *r = rn_res_find(A1); uint32_t off = (uint32_t)A3;
    if (!r || r->kind != RN_RES_STAGING || !r->obj) { RET(0); return; }
    if (!rn_cmd_done(r->size)) { static int k; if (k++ < 6) RN_LOG("lock waits: fence %llx ticket %x, copy in %llu, now %llu, from %llx\n", (unsigned long long)A2, A2 ? rd32(A2 + 0x20) : 0, (unsigned long long)r->size, (unsigned long long)rn_cmd_seq(), (unsigned long long)rd64(c->rsp)); }
    if (!rn_cmd_done(r->size)) { rn_cmd_wait(r->size); nwaits++; }      // the copy has run by the time the engine reads
    nlocks++;
    { id<MTLBuffer> b = (__bridge id<MTLBuffer>)r->obj; static int k; if (b.length <= 64 && getenv("RT_RN_DEBUG_READBACK") && k++ % 200 == 0) { float *f = b.contents; RN_LOG("readback of %u bytes: %g %g %g %g\n", (unsigned)b.length, f[0], f[1], f[2], f[3]); } }
    RET(G((uint8_t *)((__bridge id<MTLBuffer>)r->obj).contents + off));
}
static void rhi_UnlockStagingBuffer(CPU *c) { }
// void *LockStagingBuffer_RenderThread(FRHICommandListImmediate &, FRHIStagingBuffer *, FRHIGPUFence *, uint32 Offset, uint32 Size)
static void rhi_LockStagingBuffer_RenderThread(CPU *c) {
    RnRes *r = rn_res_find(A2); uint32_t off = (uint32_t)AN(4);
    if (!r || r->kind != RN_RES_STAGING || !r->obj) { RET(0); return; }
    if (!rn_cmd_done(r->size)) { static int k; if (k++ < 6) RN_LOG("lock (render thread) waits: fence %llx ticket %x, copy in %llu, now %llu, from %llx\n", (unsigned long long)A3, A3 ? rd32(A3 + 0x20) : 0, (unsigned long long)r->size, (unsigned long long)rn_cmd_seq(), (unsigned long long)rd64(c->rsp)); }
    if (!rn_cmd_done(r->size)) { rn_cmd_wait(r->size); nwaits++; }
    nlocks++;
    RET(G((uint8_t *)((__bridge id<MTLBuffer>)r->obj).contents + off));
}

/* The display is SDR. Slate marks a window HDR whenever this is not Rec.709 sRGB, and the tonemapper then
 * builds its colour-grading table for an HDR output device. */
uint32_t rn_viewport_color_space(uint64_t rhi);                       /* rn_viewport.m: ERec709_sRGB unless HDR output is on */
static void rhi_GetColorSpace(CPU *c) { RET(rn_viewport_color_space(A1)); }
static void rhi_PreferredPixelFormatHint(CPU *c) { RET((uint32_t)A1); }

// ---- GPU fences ----
// The engine's generic fence (FGenericRHIGPUFence, which the Null RHI creates) passes one frame after it is written,
// whatever the GPU has done; a readback locked then makes the render thread wait for the GPU, every frame. Here a
// fence holds, where the generic one keeps its frame number, the number of the command buffer it was written in,
// and has passed when the GPU has run that one. FGenericRHIGPUFence::Poll is replaced (tools/native.txt).
enum { FENCE_TICKET = 0x20 };       // FGenericRHIGPUFence::InsertedFrameNumber: MAX_uint32 when cleared
// void RHIWriteGPUFence(FRHIGPUFence *)
static void ctx_WriteGPUFence(CPU *c) { if (A1) wr32(A1 + FENCE_TICKET, (uint32_t)(rn_cmd_seq() & 0x7fffffff)); }
// bool FGenericRHIGPUFence::Poll() const
void rn_fence_poll(CPU *c) {
    uint32_t t = rd32(A0 + FENCE_TICKET);
    RET(t != 0xffffffffu && rn_cmd_done(t));
}

// ---- Render queries ----
// Not measured yet: an occlusion query answers "visible" and a time query the clock. But a query's result is ready
// only when the GPU has run the command buffer the query ended in, as with a fence: the engine uses time queries as
// fences (virtual texture feedback: FFeedbackGPUFencePool) and locks a staging buffer when one has its result.
#include <mach/mach_time.h>
enum { RQT_OCCLUSION = 1, RQT_ABSOLUTE_TIME = 2 };
// FRenderQueryRHIRef RHICreateRenderQuery(ERenderQueryType QueryType)
static void rhi_CreateRenderQuery(CPU *c) {
    uint64_t out = A1; uint32_t type = (uint32_t)A2;
    rn_null_call(c, 94);
    if (rd64(out)) rn_res_attach(rd64(out), RN_RES_QUERY, NULL)->format = type;
}
// void RHIEndRenderQuery(FRHIRenderQuery *)
static void ctx_EndRenderQuery(CPU *c) {
    RnRes *r = rn_res_find(A1);
    if (!r && A1) r = rn_res_attach(A1, RN_RES_QUERY, NULL);      // one made without RHICreateRenderQuery
    if (r && r->kind == RN_RES_QUERY) { r->size = rn_cmd_seq(); if (r->format == RQT_OCCLUSION) rn_query_end(r); r->dim = 0; }
}
// The engine's render thread begins and ends a query "at the top of the pipe" when it records the command, and asks
// for the result on that thread too; the commands themselves may run later, on the RHI thread. Until this use of the
// query has ended there, its result is not ready: what the query object still holds is its previous use, the
// answer for another object two frames ago (seen as geometry that pops in and out when the camera moves).
// void RHIBeginRenderQuery_TopOfPipe(FRHICommandListBase &, FRHIRenderQuery *); RHIEndRenderQuery_TopOfPipe the same
static void top_of_pipe(CPU *c, int slot) {
    RnRes *r = rn_res_find(A2);
    if (!r && A2) r = rn_res_attach(A2, RN_RES_QUERY, NULL);
    if (r && r->kind == RN_RES_QUERY) r->dim = 1;         // (a query's dim field: this use has not ended yet)
    rn_null_call(c, slot);                                // FDynamicRHI's own: the command goes into the list
}
static void rhi_BeginRenderQuery_TopOfPipe(CPU *c) { top_of_pipe(c, 97); }
static void rhi_EndRenderQuery_TopOfPipe(CPU *c) { top_of_pipe(c, 98); }
static void ctx_BeginRenderQuery(CPU *c) {
    RnRes *r = rn_res_find(A1);
    if (!r && A1) { r = rn_res_attach(A1, RN_RES_QUERY, NULL); r->format = RQT_OCCLUSION; }
    if (r && r->kind == RN_RES_QUERY && r->format == RQT_OCCLUSION) rn_query_begin(r);
}
// bool RHIGetRenderQueryResult(FRHIRenderQuery *, uint64 &OutResult, bool bWait, uint32 GPUIndex)
static void rhi_GetRenderQueryResult(CPU *c) {
    RnRes *r = rn_res_find(A1); uint64_t out = A2;
    if (!r || r->kind != RN_RES_QUERY) { RET(1); return; }                   // not ours: as the Null RHI
    if (r->dim || !r->size) { q_none[(A3 & 0xff) != 0]++; RET(0); return; }      // not ended yet: no result (the engine then takes the object for visible)
    { static int all = -1; if (all < 0) all = getenv("RT_RN_WAIT_FRAME") != NULL;      // test: wait for all that was sent, as before the split
      if (all && (A3 & 0xff)) { extern void rn_gpu_wait(void); rn_gpu_wait(); } }
    if (!rn_cmd_done(r->size)) {
        if (!(A3 & 0xff)) { q_none[2]++; RET(0); return; }
        nwaits++;
        if (!rn_cmd_wait(r->size)) { q_none[2]++; RET(0); return; }
    }
    if (out) {
        static mach_timebase_info_data_t tb; if (!tb.denom) mach_timebase_info(&tb);
        wr64(out, r->format == RQT_ABSOLUTE_TIME ? mach_absolute_time() * tb.numer / tb.denom / 1000 : rn_query_result(r));   // microseconds; samples
    }
    RET(1);
}

void rn_readback_build(void) {
    rn_rhi_set(26, rhi_CreateStagingBuffer);
    rn_rhi_set(27, rhi_LockStagingBuffer); rn_rhi_set(28, rhi_UnlockStagingBuffer);
    rn_rhi_set(29, rhi_LockStagingBuffer_RenderThread); rn_rhi_set(30, rhi_UnlockStagingBuffer);
    rn_ctx_set(28, ctx_CopyToStagingBuffer); rn_ctx_set(29, ctx_WriteGPUFence);
    rn_rhi_set(94, rhi_CreateRenderQuery); rn_rhi_set(99, rhi_GetRenderQueryResult);
    rn_ctx_set(46, ctx_BeginRenderQuery); rn_ctx_set(47, ctx_EndRenderQuery);
    rn_rhi_set(97, rhi_BeginRenderQuery_TopOfPipe); rn_rhi_set(98, rhi_EndRenderQuery_TopOfPipe);
    rn_rhi_set(121, rhi_GetColorSpace); rn_rhi_set(122, rhi_PreferredPixelFormatHint);
}
