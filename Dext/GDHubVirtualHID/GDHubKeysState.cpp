// Process-global state of the keys driver: the event ring, the arm (a lease), the feed, the masks, the snapshot, the per-slot counters and the status
// structure. One definition per process (the file is compiled into every driver process of the bundle, but only the keys process, the one of server name
// `.keys`, ever starts a service that touches it); every service of that process (the two USB interface services, the root and its user client)
// reaches the same one. The decisions themselves are in Core/GDHubKeysCore.c.
#include "GDHubKeys.h"

GKProcess gGK;

// The decline flag as a string in the built binary, so scripts/build-xcode.sh can read back which kind of driver it built (`strings`): a build made
// with --keys-decline carries "GDHUBKEYS-DECLINE=1;", every other build "GDHUBKEYS-DECLINE=0;".
#define GK_STR2(x) #x
#define GK_STR(x) GK_STR2(x)
extern "C" const char gGKBuildMarker[] __attribute__((used)) = "GDHUBKEYS-DECLINE=" GK_STR(GDHUB_KEYS_DECLINE) ";";

static_assert(sizeof(gk_event) == 16, "gk_event layout");
static_assert(sizeof(gk_iface_wire) == GK_IF_SIZE, "gk_iface_wire layout");
static_assert(offsetof(gk_iface_wire, ifNumber) == GK_IF_OFF_IF_NUMBER, "offset");
static_assert(offsetof(gk_iface_wire, pid) == GK_IF_OFF_PID, "offset");
static_assert(offsetof(gk_iface_wire, lastStartTicks) == GK_IF_OFF_LAST_START_TICKS, "offset");
static_assert(offsetof(gk_iface_wire, openStatus) == GK_IF_OFF_OPEN_STATUS, "offset");
static_assert(offsetof(gk_iface_wire, cfgTotalLength) == GK_IF_OFF_CFG_TOTAL_LEN, "offset");
static_assert(offsetof(gk_iface_wire, epAddress) == GK_IF_OFF_EP_ADDRESS, "offset");
static_assert(offsetof(gk_iface_wire, buffers) == GK_IF_OFF_BUFFERS, "offset");
static_assert(offsetof(gk_iface_wire, outstanding) == GK_IF_OFF_OUTSTANDING, "offset");
static_assert(offsetof(gk_iface_wire, packets) == GK_IF_OFF_PACKETS, "offset");
static_assert(offsetof(gk_iface_wire, errors) == GK_IF_OFF_ERRORS, "offset");
static_assert(offsetof(gk_iface_wire, cutReads) == GK_IF_OFF_CUT_READS, "offset");
static_assert(offsetof(gk_iface_wire, endOfLinkReads) == GK_IF_OFF_END_OF_LINK, "offset");
static_assert(offsetof(gk_iface_wire, retriedErrors) == GK_IF_OFF_RETRIED, "offset");
static_assert(offsetof(gk_iface_wire, pushes) == GK_IF_OFF_PUSHES, "offset");
static_assert(offsetof(gk_iface_wire, dedupeSkips) == GK_IF_OFF_DEDUPE_SKIPS, "offset");
static_assert(offsetof(gk_iface_wire, pushSeq) == GK_IF_OFF_PUSH_SEQ, "offset");
static_assert(offsetof(gk_iface_wire, firstPacketTicks) == GK_IF_OFF_FIRST_PACKET, "offset");
static_assert(offsetof(gk_iface_wire, lastPacketTicks) == GK_IF_OFF_LAST_PACKET, "offset");
static_assert(offsetof(gk_iface_wire, reportCount) == GK_IF_OFF_REPORT_COUNT, "offset");
static_assert(offsetof(gk_iface_wire, bcdDevice) == GK_IF_OFF_BCD_DEVICE, "offset");
static_assert(offsetof(gk_iface_wire, reportDescLen) == GK_IF_OFF_REPORT_DESC_LEN, "offset");
static_assert(offsetof(gk_iface_wire, consecErrMax) == GK_IF_OFF_CONSEC_ERR_MAX, "offset");
static_assert(offsetof(gk_iface_wire, stalled) == GK_IF_OFF_STALLED, "offset");
static_assert(offsetof(gk_iface_wire, restarts) == GK_IF_OFF_RESTARTS, "offset");
static_assert(offsetof(gk_iface_wire, kicks) == GK_IF_OFF_KICKS, "offset");
static_assert(offsetof(gk_iface_wire, errCode) == GK_IF_OFF_ERR_CODE, "offset");
static_assert(offsetof(gk_iface_wire, errCount) == GK_IF_OFF_ERR_COUNT, "offset");
static_assert(offsetof(gk_iface_wire, errOther) == GK_IF_OFF_ERR_OTHER, "offset");
static_assert(offsetof(gk_iface_wire, inflightMask) == GK_IF_OFF_INFLIGHT_MASK, "offset");
static_assert(offsetof(gk_iface_wire, readsIdle) == GK_IF_OFF_READS_IDLE, "offset");
static_assert(sizeof(gk_iface_wire) % 8 == 0 && offsetof(gk_iface_wire, packets) % 8 == 0, "status copies the slot as 64-bit words");

void gk_init_once(void)
{
    // The root makes the lock (a second call loses the race and frees its own). The nonce is the root's Start time.
    if (GK_ALOAD(gGK.lock) == nullptr) {
        IOLock * fresh = IOLockAlloc();
        IOLock * expected = nullptr;
        if (fresh && !__atomic_compare_exchange_n(&gGK.lock, &expected, fresh, false, __ATOMIC_ACQ_REL, __ATOMIC_ACQUIRE)) IOLockFree(fresh);
    }
    uint64_t zero = 0;
    uint64_t now = mach_absolute_time();
    (void)__atomic_compare_exchange_n(&gGK.nonce, &zero, now, false, __ATOMIC_ACQ_REL, __ATOMIC_ACQUIRE);
    for (uint32_t i = 0; i < GK_SLOT_COUNT; i++) gGK.slot[i].w.slot = i;      // identity only; the counters have the slot's service as their one writer
    GK_ASTORE(gGK.powered, 1);
}

void gk_event_add(uint16_t kind, uint16_t iface, uint32_t arg)
{
    uint32_t n = __atomic_fetch_add(&gGK.evCount, 1, __ATOMIC_RELAXED);
    gk_event * e = &gGK.ring[n % GK_EVENT_CAP];
    e->ticks = mach_absolute_time();
    e->kind = kind;
    e->iface = iface;
    e->arg = arg;
}

uint64_t gk_timebase_ns(uint64_t ticks)
{
    mach_timebase_info_data_t tb = {0, 0};
    mach_timebase_info(&tb);
    return tb.denom ? ticks * tb.numer / tb.denom : ticks;
}

// The lease's clock. mach_absolute_time and mach_timebase_info are what the driver has always used; never clock_gettime* (DriverKit's sandbox kills a
// driver that reads its own CPU time, and it is not worth finding out which other clocks it also dislikes).
uint64_t gk_uptime_ns(void)
{
    return gk_timebase_ns(mach_absolute_time());
}

// ---------------------------------------------------------------------------------------------------------------
// The arm, the gate

uint32_t gk_gate(uint32_t slot, uint32_t observedBcd, uint32_t observedDescLen, gkc_arm * armOut)
{
    gkc_arm a = {};
    if (gGK.lock) {
        IOLockLock(gGK.lock);
        a = gGK.arm;
        IOLockUnlock(gGK.lock);
    }
    if (armOut) *armOut = a;
    uint64_t now = gk_uptime_ns();
    uint32_t why = gkc_gate(&a, slot, now, observedBcd, observedDescLen, GK_ALOAD(gGK.terminating), GDHUB_KEYS_DECLINE);
    if (why == GK_DECLINE_LEASE) {
        uint64_t over = (now - a.deadlineNs) / 1000000ull;
        gk_event_add(GK_EV_LEASE_EXPIRED, (uint16_t)slot, over > 0xFFFFFFFFull ? 0xFFFFFFFFu : (uint32_t)over);
    } else if (why == GK_DECLINE_FIRMWARE) {
        gk_event_add(GK_EV_FIRMWARE, (uint16_t)slot, observedBcd);
    } else if (why == GK_DECLINE_DESCRIPTOR) {
        gk_event_add(GK_EV_DESCRIPTOR, (uint16_t)slot, observedDescLen);
    }
    return why;
}

uint32_t gk_arm(uint32_t mask, uint32_t buffers, uint32_t leaseMs, uint32_t bcd, uint32_t descLen)
{
    uint64_t now = gk_uptime_ns();
    bool changed = true;
    if (gGK.lock) {
        IOLockLock(gGK.lock);
        const gkc_arm prev = gGK.arm;
        changed = !gkc_arm_live(&prev, now) || prev.mask != mask || prev.buffers != buffers || prev.expectBcd != bcd || prev.expectDescLen != descLen;
        gkc_arm_set(&gGK.arm, mask, buffers, leaseMs, bcd, descLen, now);
        IOLockUnlock(gGK.lock);
    }
    GK_ASTORE(gGK.armNs, now);
    if (changed) {        // a renewal every 2 s adds neither an event nor a log line
        gk_event_add(GK_EV_ARMED, 0xFFFF, mask);
        GKLog("armed: mask 0x%x, %u buffers, lease %u ms", (unsigned)mask, (unsigned)buffers, (unsigned)leaseMs);
    }
    return mask;
}

void gk_disarm(void)
{
    bool was = false;
    if (gGK.lock) {
        IOLockLock(gGK.lock);
        was = gGK.arm.mask != 0;
        gkc_arm_clear(&gGK.arm);
        IOLockUnlock(gGK.lock);
    }
    if (was) {
        gk_event_add(GK_EV_DISARMED, 0xFFFF, 0);
        GKLog("disarmed: the next interface Start declines");
    }
}

// ---------------------------------------------------------------------------------------------------------------
// Services: registration, pokes

// Copies the feed (+1 on each) and the slot's masks under the lock. Start does it in one step with registering (so a feed set after it reaches the
// service's queue as a poke); a poke does it for itself.
void gk_copy_state(uint32_t slot, GKFeedCopy * out)
{
    *out = {};
    if (slot >= GK_SLOT_COUNT || !gGK.lock) return;
    IOLockLock(gGK.lock);
    out->uc = gGK.feedUC;
    out->action = gGK.feedAction;
    if (out->uc) out->uc->retain();
    if (out->action) out->action->retain();
    out->masks = gGK.masks[slot];
    IOLockUnlock(gGK.lock);
}

void gk_register_service(uint32_t slot, OSObject * svc, GKFeedCopy * out)
{
    if (out) *out = {};
    if (slot >= GK_SLOT_COUNT || !gGK.lock) return;
    IOLockLock(gGK.lock);
    gGK.slot[slot].svc = svc;
    if (out) {
        out->uc = gGK.feedUC;
        out->action = gGK.feedAction;
        if (out->uc) out->uc->retain();
        if (out->action) out->action->retain();
        out->masks = gGK.masks[slot];
    }
    IOLockUnlock(gGK.lock);
}

bool gk_unregister_service(uint32_t slot, OSObject * svc)
{
    if (slot >= GK_SLOT_COUNT || !gGK.lock) return false;
    bool was = false;
    IOLockLock(gGK.lock);
    if (gGK.slot[slot].svc == svc) { gGK.slot[slot].svc = nullptr; was = true; }
    IOLockUnlock(gGK.lock);
    return was;
}

bool gk_slot_listed(uint32_t slot)
{
    if (slot >= GK_SLOT_COUNT || !gGK.lock) return false;
    IOLockLock(gGK.lock);
    bool listed = (gGK.arm.mask & (1u << slot)) != 0;
    IOLockUnlock(gGK.lock);
    return listed;
}

// Each live service of the slots in `slotMask` gets a +1 for the time of the poke; the pokes are made with the lock dropped. Returns the slots that had one.
static uint32_t pokeSlots(uint32_t slotMask, uint32_t what)
{
    OSObject * held[GK_SLOT_COUNT] = {};
    uint32_t reached = 0;
    if (!gGK.lock) return 0;
    IOLockLock(gGK.lock);
    for (uint32_t i = 0; i < GK_SLOT_COUNT; i++) {
        if (!(slotMask & (1u << i))) continue;
        held[i] = gGK.slot[i].svc;
        if (held[i]) { held[i]->retain(); reached |= (1u << i); }
    }
    IOLockUnlock(gGK.lock);
    for (uint32_t i = 0; i < GK_SLOT_COUNT; i++) {
        if (!held[i]) continue;
        gk_service_poke(held[i], what);
        held[i]->release();
    }
    return reached;
}

void gk_feed_set(IOUserClient * uc, OSAction * action)
{
    if (!gGK.lock || !uc || !action) return;
    uc->retain();
    action->retain();
    IOLockLock(gGK.lock);
    IOUserClient * oldUC = gGK.feedUC;
    OSAction * oldAction = gGK.feedAction;
    gGK.feedUC = uc;
    gGK.feedAction = action;
    IOLockUnlock(gGK.lock);
    pokeSlots(GK_MASK_ALL, GK_POKE_FEED);            // each service takes the new feed on its own queue; until then it still holds the old one (+1)
    if (oldAction) oldAction->release();
    if (oldUC) oldUC->release();
    gk_event_add(GK_EV_FEED_REGISTERED, 0xFFFF, 0);
    GKLog("feed registered");
}

void gk_feed_end(IOUserClient * uc)
{
    if (!gGK.lock) return;
    IOUserClient * oldUC = nullptr;
    OSAction * oldAction = nullptr;
    IOLockLock(gGK.lock);
    if (gGK.feedUC == uc) {
        oldUC = gGK.feedUC;
        oldAction = gGK.feedAction;
        gGK.feedUC = nullptr;
        gGK.feedAction = nullptr;
    }
    IOLockUnlock(gGK.lock);
    if (!oldUC) return;                              // this user client was not the feed's (never registered, or replaced)
    pokeSlots(GK_MASK_ALL, GK_POKE_FEED);            // the services drop their copies on their own queues
    if (oldAction) oldAction->release();
    oldUC->release();
    gk_event_add(GK_EV_FEED_ENDED, 0xFFFF, 0);
    GKLog("feed ended");
}

void gk_set_masks(uint32_t slot, uint32_t reportId, const uint8_t * mask32)
{
    if (slot >= GK_SLOT_COUNT || !gGK.lock) return;
    IOLockLock(gGK.lock);
    gkc_masks_set(&gGK.masks[slot], reportId, mask32);
    IOLockUnlock(gGK.lock);
    pokeSlots(1u << slot, GK_POKE_MASKS);
}

uint32_t gk_kick(uint32_t slotMask)
{
    gk_event_add(GK_EV_KICK, 0xFFFF, slotMask);
    return pokeSlots(slotMask & GK_MASK_ALL, GK_POKE_KICK);
}

// devTerminate's pattern: after this flag a Start declines (so nothing keeps the process alive), then each live interface service is
// terminated (its Stop closes the interface and Apple's driver can take it). +1 on each while the lock is dropped.
void gk_terminate_services(void)
{
    GK_ASTORE(gGK.terminating, 1);
    OSObject * held[GK_SLOT_COUNT] = {};
    if (gGK.lock) {
        IOLockLock(gGK.lock);
        for (uint32_t i = 0; i < GK_SLOT_COUNT; i++) {
            held[i] = gGK.slot[i].svc;
            if (held[i]) held[i]->retain();
        }
        IOLockUnlock(gGK.lock);
    }
    for (uint32_t i = 0; i < GK_SLOT_COUNT; i++) {
        if (!held[i]) continue;
        IOService * s = OSDynamicCast(IOService, held[i]);
        kern_return_t kr = s ? s->Terminate(0) : kIOReturnBadArgument;
        GKLog("terminate: slot %u Terminate returned 0x%x", (unsigned)i, (unsigned)kr);
        held[i]->release();
    }
}

// ---------------------------------------------------------------------------------------------------------------
// Status and snapshot

static inline void put32(uint8_t * b, uint32_t off, uint32_t v) { memcpy(b + off, &v, 4); }
static inline void put64(uint8_t * b, uint32_t off, uint64_t v) { memcpy(b + off, &v, 8); }
static inline void put16(uint8_t * b, uint32_t off, uint16_t v) { memcpy(b + off, &v, 2); }

void gk_build_status(uint8_t * buf)
{
    memset(buf, 0, GK_STATUS_SIZE);
    mach_timebase_info_data_t tb = {0, 0};
    mach_timebase_info(&tb);
    gkc_arm arm = {};
    if (gGK.lock) {
        IOLockLock(gGK.lock);
        arm = gGK.arm;
        IOLockUnlock(gGK.lock);
    }
    uint64_t nowTicks = mach_absolute_time();
    uint64_t nowNs = tb.denom ? nowTicks * tb.numer / tb.denom : nowTicks;
    uint32_t flags = 0;
    if (gkc_arm_live(&arm, nowNs)) flags |= GK_FLAG_ARMED;
    if (GDHUB_KEYS_DECLINE) flags |= GK_FLAG_DECLINE_BUILD;
    if (GK_ALOAD(gGK.terminating)) flags |= GK_FLAG_TERMINATING;
    if (GK_ALOAD(gGK.powered)) flags |= GK_FLAG_POWERED;
    put16(buf, GK_ST_OFF_VERSION, GK_STATUS_VERSION);
    put16(buf, GK_ST_OFF_SIZE, GK_STATUS_SIZE);
    put32(buf, GK_ST_OFF_BUILD, (uint32_t)GDHUB_DEXT_BUILD);
    put64(buf, GK_ST_OFF_NONCE, GK_ALOAD(gGK.nonce));
    put32(buf, GK_ST_OFF_PID, (uint32_t)getpid());
    put32(buf, GK_ST_OFF_ARM_MASK, arm.mask);
    put32(buf, GK_ST_OFF_FLAGS, flags);
    put32(buf, GK_ST_OFF_ARM_BUFFERS, arm.buffers);
    put32(buf, GK_ST_OFF_ROOT_STARTS, GK_ALOAD(gGK.rootStarts));
    put32(buf, GK_ST_OFF_ROOT_STOPS, GK_ALOAD(gGK.rootStops));
    put64(buf, GK_ST_OFF_NOW_TICKS, nowTicks);
    put32(buf, GK_ST_OFF_TB_NUMER, tb.numer);
    put32(buf, GK_ST_OFF_TB_DENOM, tb.denom);
    put32(buf, GK_ST_OFF_ARM_LEASE_MS, arm.leaseMs);
    put32(buf, GK_ST_OFF_ARM_BCD, arm.expectBcd);
    // No CPU time from inside the driver: DriverKit's sandbox SIGKILLs a driver that calls getrusage, which clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID)
    // does (build 26, 2026-12-11: the first status call killed the keys process). The CPU is measured from the Mac side (ps on the keys process).
    put64(buf, GK_ST_OFF_UPTIME_NS, nowNs);
    uint32_t total = GK_ALOAD(gGK.evCount);
    put32(buf, GK_ST_OFF_EVENT_COUNT, total);
    put32(buf, GK_ST_OFF_EVENT_CAP, GK_EVENT_CAP);
    put32(buf, GK_ST_OFF_IFACE_COUNT, GK_SLOT_COUNT);
    put32(buf, GK_ST_OFF_IFACE_STRIDE, GK_IF_SIZE);
    put32(buf, GK_ST_OFF_EVENT_OFFSET, GK_ST_HEADER_SIZE);
    put32(buf, GK_ST_OFF_IFACE_OFFSET, GK_ST_HEADER_SIZE + GK_EVENT_CAP * GK_ST_EVENT_BYTES);
    put64(buf, GK_ST_OFF_ARM_DEADLINE_NS, arm.deadlineNs);
    put32(buf, GK_ST_OFF_ARM_DESC_LEN, arm.expectDescLen);
    put32(buf, GK_ST_OFF_FEED, GK_ALOAD(gGK.feedUC) != nullptr ? 1u : 0u);
    put64(buf, GK_ST_OFF_ARM_NS, GK_ALOAD(gGK.armNs));
    // Events, oldest first: the last min(total, cap) of them.
    uint32_t n = total < GK_EVENT_CAP ? total : GK_EVENT_CAP;
    uint32_t first = total - n;
    for (uint32_t i = 0; i < n; i++) memcpy(buf + GK_ST_HEADER_SIZE + i * GK_ST_EVENT_BYTES, &gGK.ring[(first + i) % GK_EVENT_CAP], GK_ST_EVENT_BYTES);
    // The interface slots: no lock and no seqlock. Each 64-bit word is read once with a relaxed atomic load, so a counter is never torn; two fields may be
    // one read apart, which the status tolerates.
    for (uint32_t i = 0; i < GK_SLOT_COUNT; i++) {
        uint8_t * dst = buf + GK_ST_HEADER_SIZE + GK_EVENT_CAP * GK_ST_EVENT_BYTES + i * GK_IF_SIZE;
        const uint64_t * src = reinterpret_cast<const uint64_t *>(&gGK.slot[i].w);
        for (uint32_t k = 0; k < GK_IF_SIZE / 8; k++) {
            uint64_t v = __atomic_load_n(&src[k], __ATOMIC_RELAXED);
            memcpy(dst + 8 * k, &v, 8);
        }
    }
}

void gk_build_snapshot(uint8_t * buf)
{
    gkc_snap_pack(gGK.snap, GK_SLOT_COUNT, GK_ALOAD(gGK.nonce), buf);
}
