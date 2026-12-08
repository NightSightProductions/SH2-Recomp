// The engine's IRHICommandContext, as an object of ours: where the render thread's commands arrive (draws, state,
// render passes, copies). Built like rn_rhi.c's table: a native where one is written, otherwise a trap that names
// the slot. ctx_slots.h has the D3D11 RHI's implementation of each slot to read.
#include "rn.h"

RnCtx rn_ctx;
static uint64_t vtable[CTX_SLOT_COUNT_MAX];

#define X(slot, name, d3d11) static void trap_##slot(CPU *c) { rn_trap(c, "IRHICommandContext", slot, #name); }
#include "ctx_slots.h"
#undef X

// Each native runs inside an autorelease pool of its own: the engine's threads have none, and what Metal hands back
// autoreleased (a texture view's buffer, for one) was never let go without (see rn_rhi.c).
extern void *objc_autoreleasePoolPush(void); extern void objc_autoreleasePoolPop(void *);
static gfn impl[CTX_SLOT_COUNT_MAX];
#define X(slot, name, d3d11) static void pooled_##slot(CPU *c) { void *p = objc_autoreleasePoolPush(); impl[slot](c); objc_autoreleasePoolPop(p); }
#include "ctx_slots.h"
#undef X
static const gfn pooled[] = {
#define X(slot, name, d3d11) [slot] = pooled_##slot,
#include "ctx_slots.h"
#undef X
};
void rn_ctx_set(int slot, gfn fn) { impl[slot] = fn; vtable[slot] = rt_host_fn(pooled[slot], "IRHICommandContext (Metal)"); }

static void ctx_GetPipeline(CPU *c) { RET(1); }   // slot 1: ERHIPipeline::Graphics

void rn_ctx_build(void) {
    static const gfn traps[] = {
#define X(slot, name, d3d11) [slot] = trap_##slot,
#include "ctx_slots.h"
#undef X
    };
    static const char *const names[] = {
#define X(slot, name, d3d11) [slot] = "IRHICommandContext::" #name " (not implemented)",
#include "ctx_slots.h"
#undef X
    };
    for (int i = 0; i < CTX_SLOT_COUNT; i++) vtable[i] = rt_host_fn(traps[i], names[i]);
    rn_ctx_set(1, ctx_GetPipeline);
    rn_ctx.vtable = G(vtable);
}
