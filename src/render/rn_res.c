// Engine resources and their Metal objects. The engine-side object of a resource (FRHIBuffer, FRHITexture...) is the
// one the Null RHI makes; the Metal object is attached to its address here, and released when the engine destroys
// it: the object's vtable is swapped for a copy whose destructor slot is ours.
#include <pthread.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include "rn.h"

#define BUCKETS (1 << 20)      // the game has a few hundred thousand resources alive
static RnRes *buckets[BUCKETS];
static pthread_rwlock_t lock = PTHREAD_RWLOCK_INITIALIZER;
static inline unsigned bucket(uint64_t g) { return (unsigned)((g >> 4) * 0x9E3779B97F4A7C15ull >> 44); }

// one copy per class of engine object: the original vtable and ours
#define VT_SLOTS 32
static struct { uint64_t orig; uint64_t copy[VT_SLOTS]; } classes[64];
static int nclasses;
static void res_dtor(CPU *c);
static uint64_t class_vtable(uint64_t orig) {   // write-locked
    for (int i = 0; i < nclasses; i++) if (classes[i].orig == orig) return G(classes[i].copy);
    if (nclasses == 64) { RN_LOG("too many resource classes\n"); abort(); }
    classes[nclasses].orig = orig;
    for (int i = 0; i < VT_SLOTS; i++) classes[nclasses].copy[i] = rd64(orig + 8 * i);
    classes[nclasses].copy[0] = rt_host_fn(res_dtor, "resource destructor (Metal)");
    return G(classes[nclasses++].copy);
}

RnRes *rn_res_attach(uint64_t guest, int kind, void *obj) {
    RnRes *r = calloc(1, sizeof *r);
    r->guest = guest; r->kind = kind; r->obj = obj;
    pthread_rwlock_wrlock(&lock);
    r->vtable = rd64(guest);
    wr64(guest, class_vtable(r->vtable));
    r->next = buckets[bucket(guest)]; __atomic_store_n(&buckets[bucket(guest)], r, __ATOMIC_RELEASE);
    pthread_rwlock_unlock(&lock);
    return r;
}
RnRes *rn_res_find(uint64_t guest) {
    // Without the lock (a draw looks up some twenty resources: the lock's two calls were a tenth of the render
    // thread's time). A chain is only ever changed by one pointer store, under the write lock, and a record taken off
    // is freed seconds later (res_dtor), so a reader that is on it goes on to the rest of the chain.
    if (!guest) return NULL;
    RnRes *r = __atomic_load_n(&buckets[bucket(guest)], __ATOMIC_ACQUIRE);
    while (r && r->guest != guest) r = __atomic_load_n(&r->next, __ATOMIC_ACQUIRE);
    return r;
}
// the engine's (deleting) destructor of an object that has a Metal one
static void res_dtor(CPU *c) {
    uint64_t guest = A0;
    pthread_rwlock_wrlock(&lock);
    RnRes **p = &buckets[bucket(guest)], *r;
    while ((r = *p) && r->guest != guest) p = &r->next;
    if (r) __atomic_store_n(p, r->next, __ATOMIC_RELEASE);
    // records taken off two seconds ago or more: no lookup is still on them
    static struct { RnRes *r; uint64_t at; } *old; static size_t nold, cap, head;
    uint64_t now = clock_gettime_nsec_np(CLOCK_MONOTONIC);
    while (head < nold && now - old[head].at > 2000000000ull) free(old[head++].r);
    if (head && head == nold) head = nold = 0;
    else if (head > 4096) { memmove(old, old + head, (nold - head) * sizeof *old); nold -= head; head = 0; }
    if (r) {
        if (nold == cap) { cap = cap ? cap * 2 : 1024; old = realloc(old, cap * sizeof *old); }
        old[nold].r = r; old[nold++].at = now;
    }
    pthread_rwlock_unlock(&lock);
    if (!r) { RN_LOG("destructor of an unknown resource %llx\n", (unsigned long long)guest); abort(); }
    wr64(guest, r->vtable);
    gfn f = rt_find_func(rd64(r->vtable));
    rn_res_release(r);
    f(c);           // the engine's own destructor (pops the return address; so will our caller)
    c->rsp -= 8;
}
