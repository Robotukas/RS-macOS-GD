// Process-global state of the keys driver: the event ring, the arm flag, the per-slot counters and their seqlock, and the status
// structure. One definition per process (the file is compiled into every driver process of the bundle, but only the keys process, the one
// of server name `.keys`, ever starts a service that touches it); every service of that process (the two USB interface services, the root
// and its user client) reaches the same one.
#include "GDHubKeys.h"

GKProcess gGK;

// The decline flag as a string in the built binary, so scripts/build-xcode.sh can read back which kind of driver it built (`strings`): a build made
// with --keys-decline carries "GDHUBKEYS-DECLINE=1;", every other build "GDHUBKEYS-DECLINE=0;".
#define GK_STR2(x) #x
#define GK_STR(x) GK_STR2(x)
extern "C" const char gGKBuildMarker[] __attribute__((used)) = "GDHUBKEYS-DECLINE=" GK_STR(GDHUB_KEYS_DECLINE) ";";

static_assert(sizeof(gk_event) == 16, "gk_event layout");
static_assert(sizeof(gk_report) == GK_REPORT_SIZE, "gk_report layout");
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
static_assert(offsetof(gk_iface_wire, firstPacketTicks) == GK_IF_OFF_FIRST_PACKET, "offset");
static_assert(offsetof(gk_iface_wire, deltaCount) == GK_IF_OFF_DELTA_COUNT, "offset");
static_assert(offsetof(gk_iface_wire, deltaHist) == GK_IF_OFF_DELTA_HIST, "offset");
static_assert(offsetof(gk_iface_wire, errCode) == GK_IF_OFF_ERR_CODE, "offset");
static_assert(offsetof(gk_iface_wire, errOther) == GK_IF_OFF_ERR_OTHER, "offset");
static_assert(offsetof(gk_iface_wire, stalled) == GK_IF_OFF_STALLED, "offset");
static_assert(offsetof(gk_iface_wire, reports) == GK_IF_OFF_REPORTS, "offset");
static_assert(offsetof(gk_report, lastLen) == GK_REPORT_OFF_LAST_LEN, "offset");
static_assert(offsetof(gk_report, lastFirstByte) == GK_REPORT_OFF_FIRST_BYTE, "offset");
static_assert(offsetof(gk_report, last) == GK_REPORT_OFF_LAST, "offset");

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
    for (uint32_t i = 0; i < GK_SLOT_COUNT; i++) gGK.slot[i].w.slot = i;      // identity only; the counters are read-modify-write by the slot's service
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

uint32_t gk_gate(void)
{
#if GDHUB_KEYS_DECLINE
    return GK_DECLINE_BUILD;
#else
    if (GK_ALOAD(gGK.terminating)) return GK_DECLINE_TERMINATING;
    if (!GK_ALOAD(gGK.armed)) return GK_DECLINE_NOT_ARMED;
    return GK_DECLINE_NONE;
#endif
}

void gk_slot_write_begin(GKSlot * s)
{
    __atomic_fetch_add(&s->seq, 1, __ATOMIC_ACQ_REL);      // odd: a write is in progress (fetch_add: an old and a new instance may overlap once)
}

void gk_slot_write_end(GKSlot * s)
{
    __atomic_fetch_add(&s->seq, 1, __ATOMIC_RELEASE);      // even again
}

void gk_register_service(uint32_t slot, OSObject * svc)
{
    if (slot >= GK_SLOT_COUNT || !gGK.lock) return;
    IOLockLock(gGK.lock);
    gGK.slot[slot].svc = svc;
    IOLockUnlock(gGK.lock);
}

void gk_unregister_service(uint32_t slot, OSObject * svc)
{
    if (slot >= GK_SLOT_COUNT || !gGK.lock) return;
    IOLockLock(gGK.lock);
    if (gGK.slot[slot].svc == svc) gGK.slot[slot].svc = nullptr;
    IOLockUnlock(gGK.lock);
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

uint64_t gk_timebase_ns(uint64_t ticks)
{
    mach_timebase_info_data_t tb = {0, 0};
    mach_timebase_info(&tb);
    return tb.denom ? ticks * tb.numer / tb.denom : ticks;
}

static inline void put32(uint8_t * b, uint32_t off, uint32_t v) { memcpy(b + off, &v, 4); }
static inline void put64(uint8_t * b, uint32_t off, uint64_t v) { memcpy(b + off, &v, 8); }
static inline void put16(uint8_t * b, uint32_t off, uint16_t v) { memcpy(b + off, &v, 2); }

void gk_build_status(uint8_t * buf)
{
    memset(buf, 0, GK_STATUS_SIZE);
    mach_timebase_info_data_t tb = {0, 0};
    mach_timebase_info(&tb);
    uint32_t flags = 0;
    if (GK_ALOAD(gGK.armed)) flags |= GK_FLAG_ARMED;
    if (GDHUB_KEYS_DECLINE) flags |= GK_FLAG_DECLINE_BUILD;
    if (GK_ALOAD(gGK.terminating)) flags |= GK_FLAG_TERMINATING;
    if (GK_ALOAD(gGK.powered)) flags |= GK_FLAG_POWERED;
    put16(buf, GK_ST_OFF_VERSION, GK_STATUS_VERSION);
    put16(buf, GK_ST_OFF_SIZE, GK_STATUS_SIZE);
    put32(buf, GK_ST_OFF_BUILD, (uint32_t)GDHUB_DEXT_BUILD);
    put64(buf, GK_ST_OFF_NONCE, GK_ALOAD(gGK.nonce));
    put32(buf, GK_ST_OFF_PID, (uint32_t)getpid());
    put32(buf, GK_ST_OFF_FLAGS, flags);
    put32(buf, GK_ST_OFF_ARM_BUFFERS, GK_ALOAD(gGK.armBuffers));
    put32(buf, GK_ST_OFF_ROOT_STARTS, GK_ALOAD(gGK.rootStarts));
    put32(buf, GK_ST_OFF_ROOT_STOPS, GK_ALOAD(gGK.rootStops));
    put64(buf, GK_ST_OFF_NOW_TICKS, mach_absolute_time());
    put32(buf, GK_ST_OFF_TB_NUMER, tb.numer);
    put32(buf, GK_ST_OFF_TB_DENOM, tb.denom);
    // No CPU time from inside the driver: DriverKit's sandbox SIGKILLs a driver that calls getrusage, which
    // clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID) does (build 26, 2026-12-11: the first status call killed the keys process). Q13 is
    // measured from the Mac side (ps on the keys process). The field stays, always 0; the app reads 0 as "not measured here". Uptime comes
    // from mach_absolute_time and mach_timebase_info, both proven in this process (init and the lines above), never from clock_gettime.
    put64(buf, GK_ST_OFF_CPU_NS, 0);
    put64(buf, GK_ST_OFF_UPTIME_NS, gk_timebase_ns(mach_absolute_time()));
    uint32_t total = GK_ALOAD(gGK.evCount);
    put32(buf, GK_ST_OFF_EVENT_COUNT, total);
    put32(buf, GK_ST_OFF_EVENT_CAP, GK_EVENT_CAP);
    put32(buf, GK_ST_OFF_IFACE_COUNT, GK_SLOT_COUNT);
    put32(buf, GK_ST_OFF_IFACE_STRIDE, GK_IF_SIZE);
    put32(buf, GK_ST_OFF_EVENT_OFFSET, GK_ST_HEADER_SIZE);
    put32(buf, GK_ST_OFF_IFACE_OFFSET, GK_ST_HEADER_SIZE + GK_EVENT_CAP * GK_ST_EVENT_BYTES);
    put64(buf, GK_ST_OFF_ARM_NS, GK_ALOAD(gGK.armNs));
    // Events, oldest first: the last min(total, cap) of them.
    uint32_t n = total < GK_EVENT_CAP ? total : GK_EVENT_CAP;
    uint32_t first = total - n;
    for (uint32_t i = 0; i < n; i++) memcpy(buf + GK_ST_HEADER_SIZE + i * GK_ST_EVENT_BYTES, &gGK.ring[(first + i) % GK_EVENT_CAP], GK_ST_EVENT_BYTES);
    // The interface slots, each under its seqlock (a few tries; a block that never settles is copied as it is).
    for (uint32_t i = 0; i < GK_SLOT_COUNT; i++) {
        uint8_t * dst = buf + GK_ST_HEADER_SIZE + GK_EVENT_CAP * GK_ST_EVENT_BYTES + i * GK_IF_SIZE;
        for (int tries = 0; tries < 8; tries++) {
            uint32_t s1 = __atomic_load_n(&gGK.slot[i].seq, __ATOMIC_ACQUIRE);
            memcpy(dst, &gGK.slot[i].w, GK_IF_SIZE);
            __atomic_thread_fence(__ATOMIC_ACQUIRE);
            uint32_t s2 = __atomic_load_n(&gGK.slot[i].seq, __ATOMIC_RELAXED);
            if (s1 == s2 && !(s1 & 1)) break;
        }
    }
}
