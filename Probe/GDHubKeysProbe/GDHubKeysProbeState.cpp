// Process-global state of the keys probe: the event ring, the arm flag, the per-slot counters and their seqlock, and the status
// structure. One definition per process; every service of the process (the two USB interface services, the root and its user client)
// reaches the same one, which is exactly what Q11 asks (do they share a process?).
#include "GDHubKeysProbe.h"

KPProcess gKP;

static_assert(sizeof(kp_event) == 16, "kp_event layout");
static_assert(sizeof(kp_report) == KP_REPORT_SIZE, "kp_report layout");
static_assert(sizeof(kp_iface_wire) == KP_IF_SIZE, "kp_iface_wire layout");
static_assert(offsetof(kp_iface_wire, ifNumber) == KP_IF_OFF_IF_NUMBER, "offset");
static_assert(offsetof(kp_iface_wire, pid) == KP_IF_OFF_PID, "offset");
static_assert(offsetof(kp_iface_wire, lastStartTicks) == KP_IF_OFF_LAST_START_TICKS, "offset");
static_assert(offsetof(kp_iface_wire, openStatus) == KP_IF_OFF_OPEN_STATUS, "offset");
static_assert(offsetof(kp_iface_wire, cfgTotalLength) == KP_IF_OFF_CFG_TOTAL_LEN, "offset");
static_assert(offsetof(kp_iface_wire, epAddress) == KP_IF_OFF_EP_ADDRESS, "offset");
static_assert(offsetof(kp_iface_wire, buffers) == KP_IF_OFF_BUFFERS, "offset");
static_assert(offsetof(kp_iface_wire, outstanding) == KP_IF_OFF_OUTSTANDING, "offset");
static_assert(offsetof(kp_iface_wire, packets) == KP_IF_OFF_PACKETS, "offset");
static_assert(offsetof(kp_iface_wire, firstPacketTicks) == KP_IF_OFF_FIRST_PACKET, "offset");
static_assert(offsetof(kp_iface_wire, deltaCount) == KP_IF_OFF_DELTA_COUNT, "offset");
static_assert(offsetof(kp_iface_wire, deltaHist) == KP_IF_OFF_DELTA_HIST, "offset");
static_assert(offsetof(kp_iface_wire, errCode) == KP_IF_OFF_ERR_CODE, "offset");
static_assert(offsetof(kp_iface_wire, errOther) == KP_IF_OFF_ERR_OTHER, "offset");
static_assert(offsetof(kp_iface_wire, stalled) == KP_IF_OFF_STALLED, "offset");
static_assert(offsetof(kp_iface_wire, reports) == KP_IF_OFF_REPORTS, "offset");
static_assert(offsetof(kp_report, lastLen) == KP_REPORT_OFF_LAST_LEN, "offset");
static_assert(offsetof(kp_report, lastFirstByte) == KP_REPORT_OFF_FIRST_BYTE, "offset");
static_assert(offsetof(kp_report, last) == KP_REPORT_OFF_LAST, "offset");

void kp_init_once(void)
{
    // The first root to run makes the lock; a root that loses the race frees its own. The nonce is the first root's Start time.
    if (KP_ALOAD(gKP.lock) == nullptr) {
        IOLock * fresh = IOLockAlloc();
        IOLock * expected = nullptr;
        if (fresh && !__atomic_compare_exchange_n(&gKP.lock, &expected, fresh, false, __ATOMIC_ACQ_REL, __ATOMIC_ACQUIRE)) IOLockFree(fresh);
    }
    uint64_t zero = 0;
    uint64_t now = mach_absolute_time();
    (void)__atomic_compare_exchange_n(&gKP.nonce, &zero, now, false, __ATOMIC_ACQ_REL, __ATOMIC_ACQUIRE);
    for (uint32_t i = 0; i < KP_SLOT_COUNT; i++) gKP.slot[i].w.slot = i;      // identity only; the counters are read-modify-write by the slot's service
    KP_ASTORE(gKP.powered, 1);
}

void kp_event_add(uint16_t kind, uint16_t iface, uint32_t arg)
{
    uint32_t n = __atomic_fetch_add(&gKP.evCount, 1, __ATOMIC_RELAXED);
    kp_event * e = &gKP.ring[n % KP_EVENT_CAP];
    e->ticks = mach_absolute_time();
    e->kind = kind;
    e->iface = iface;
    e->arg = arg;
}

uint32_t kp_gate(void)
{
#if KEYS_PROBE_DECLINE
    return KP_DECLINE_BUILD;
#else
    if (KP_ALOAD(gKP.terminating)) return KP_DECLINE_TERMINATING;
    if (!KP_ALOAD(gKP.armed)) return KP_DECLINE_NOT_ARMED;
    return KP_DECLINE_NONE;
#endif
}

void kp_slot_write_begin(KPSlot * s)
{
    __atomic_fetch_add(&s->seq, 1, __ATOMIC_ACQ_REL);      // odd: a write is in progress (fetch_add: an old and a new instance may overlap once)
}

void kp_slot_write_end(KPSlot * s)
{
    __atomic_fetch_add(&s->seq, 1, __ATOMIC_RELEASE);      // even again
}

void kp_register_service(uint32_t slot, OSObject * svc)
{
    if (slot >= KP_SLOT_COUNT || !gKP.lock) return;
    IOLockLock(gKP.lock);
    gKP.slot[slot].svc = svc;
    IOLockUnlock(gKP.lock);
}

void kp_unregister_service(uint32_t slot, OSObject * svc)
{
    if (slot >= KP_SLOT_COUNT || !gKP.lock) return;
    IOLockLock(gKP.lock);
    if (gKP.slot[slot].svc == svc) gKP.slot[slot].svc = nullptr;
    IOLockUnlock(gKP.lock);
}

// devTerminate's pattern: after this flag a Start declines (so nothing keeps the process alive), then each live interface service is
// terminated (its Stop closes the interface and Apple's driver can take it). +1 on each while the lock is dropped.
void kp_terminate_services(void)
{
    KP_ASTORE(gKP.terminating, 1);
    OSObject * held[KP_SLOT_COUNT] = {};
    if (gKP.lock) {
        IOLockLock(gKP.lock);
        for (uint32_t i = 0; i < KP_SLOT_COUNT; i++) {
            held[i] = gKP.slot[i].svc;
            if (held[i]) held[i]->retain();
        }
        IOLockUnlock(gKP.lock);
    }
    for (uint32_t i = 0; i < KP_SLOT_COUNT; i++) {
        if (!held[i]) continue;
        IOService * s = OSDynamicCast(IOService, held[i]);
        kern_return_t kr = s ? s->Terminate(0) : kIOReturnBadArgument;
        KPLog("terminate: slot %u Terminate returned 0x%x", (unsigned)i, (unsigned)kr);
        held[i]->release();
    }
}

uint64_t kp_timebase_ns(uint64_t ticks)
{
    mach_timebase_info_data_t tb = {0, 0};
    mach_timebase_info(&tb);
    return tb.denom ? ticks * tb.numer / tb.denom : ticks;
}

static inline void put32(uint8_t * b, uint32_t off, uint32_t v) { memcpy(b + off, &v, 4); }
static inline void put64(uint8_t * b, uint32_t off, uint64_t v) { memcpy(b + off, &v, 8); }
static inline void put16(uint8_t * b, uint32_t off, uint16_t v) { memcpy(b + off, &v, 2); }

void kp_build_status(uint8_t * buf, uint32_t role)
{
    memset(buf, 0, KP_STATUS_SIZE);
    mach_timebase_info_data_t tb = {0, 0};
    mach_timebase_info(&tb);
    uint32_t flags = 0;
    if (KP_ALOAD(gKP.armed)) flags |= KP_FLAG_ARMED;
    if (KEYS_PROBE_DECLINE) flags |= KP_FLAG_DECLINE_BUILD;
    if (KP_ALOAD(gKP.terminating)) flags |= KP_FLAG_TERMINATING;
    if (KP_ALOAD(gKP.powered)) flags |= KP_FLAG_POWERED;
    put16(buf, KP_ST_OFF_VERSION, KP_STATUS_VERSION);
    put16(buf, KP_ST_OFF_SIZE, KP_STATUS_SIZE);
    put32(buf, KP_ST_OFF_BUILD, (uint32_t)KEYS_PROBE_BUILD);
    put64(buf, KP_ST_OFF_NONCE, KP_ALOAD(gKP.nonce));
    put32(buf, KP_ST_OFF_PID, (uint32_t)getpid());
    put32(buf, KP_ST_OFF_ROLE, role);
    put32(buf, KP_ST_OFF_FLAGS, flags);
    put32(buf, KP_ST_OFF_ARM_BUFFERS, KP_ALOAD(gKP.armBuffers));
    put32(buf, KP_ST_OFF_ROOT_STARTS, KP_ALOAD(gKP.rootStarts));
    put32(buf, KP_ST_OFF_ROOT_STOPS, KP_ALOAD(gKP.rootStops));
    put64(buf, KP_ST_OFF_NOW_TICKS, mach_absolute_time());
    put32(buf, KP_ST_OFF_TB_NUMER, tb.numer);
    put32(buf, KP_ST_OFF_TB_DENOM, tb.denom);
    put64(buf, KP_ST_OFF_CPU_NS, clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID));
    put64(buf, KP_ST_OFF_UPTIME_NS, clock_gettime_nsec_np(CLOCK_UPTIME_RAW));
    uint32_t total = KP_ALOAD(gKP.evCount);
    put32(buf, KP_ST_OFF_EVENT_COUNT, total);
    put32(buf, KP_ST_OFF_EVENT_CAP, KP_EVENT_CAP);
    put32(buf, KP_ST_OFF_IFACE_COUNT, KP_SLOT_COUNT);
    put32(buf, KP_ST_OFF_IFACE_STRIDE, KP_IF_SIZE);
    put32(buf, KP_ST_OFF_EVENT_OFFSET, KP_ST_HEADER_SIZE);
    put32(buf, KP_ST_OFF_IFACE_OFFSET, KP_ST_HEADER_SIZE + KP_EVENT_CAP * KP_ST_EVENT_BYTES);
    put64(buf, KP_ST_OFF_ARM_NS, KP_ALOAD(gKP.armNs));
    // Events, oldest first: the last min(total, cap) of them.
    uint32_t n = total < KP_EVENT_CAP ? total : KP_EVENT_CAP;
    uint32_t first = total - n;
    for (uint32_t i = 0; i < n; i++) memcpy(buf + KP_ST_HEADER_SIZE + i * KP_ST_EVENT_BYTES, &gKP.ring[(first + i) % KP_EVENT_CAP], KP_ST_EVENT_BYTES);
    // The interface slots, each under its seqlock (a few tries; a block that never settles is copied as it is).
    for (uint32_t i = 0; i < KP_SLOT_COUNT; i++) {
        uint8_t * dst = buf + KP_ST_HEADER_SIZE + KP_EVENT_CAP * KP_ST_EVENT_BYTES + i * KP_IF_SIZE;
        for (int tries = 0; tries < 8; tries++) {
            uint32_t s1 = __atomic_load_n(&gKP.slot[i].seq, __ATOMIC_ACQUIRE);
            memcpy(dst, &gKP.slot[i].w, KP_IF_SIZE);
            __atomic_thread_fence(__ATOMIC_ACQUIRE);
            uint32_t s2 = __atomic_load_n(&gKP.slot[i].seq, __ATOMIC_RELAXED);
            if (s1 == s2 && !(s1 & 1)) break;
        }
    }
}
