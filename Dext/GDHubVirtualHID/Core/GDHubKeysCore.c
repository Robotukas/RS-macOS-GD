/*
 * The receiver-keys driver's DriverKit-free decisions, see GDHubKeysCore.h. No allocation, no libc, no locks, no clock; the only state is what the
 * caller hands in. Everything a completion calls (dedupe, push packing, snapshot, error rule) is a short loop over at most 32 bytes.
 */
#include "GDHubKeysCore.h"

#define GKC_LOAD(x)         __atomic_load_n(&(x), __ATOMIC_RELAXED)
#define GKC_STORE(x, v)     __atomic_store_n(&(x), (v), __ATOMIC_RELAXED)

/* ------------------------------------------------------------------------------------------------------------- the gate */

uint32_t gkc_arm_validate(uint32_t mask, uint32_t buffers, uint32_t leaseMs, uint32_t expectBcd, uint32_t expectDescLen)
{
    if (mask == 0 || (mask & ~(uint32_t)GK_MASK_ALL) != 0) return GKC_E_MASK;
    if (buffers < 1 || buffers > GK_MAX_BUFFERS) return GKC_E_BUFFERS;
    if (leaseMs < 1 || leaseMs > GK_LEASE_MAX_MS) return GKC_E_LEASE;
    if (expectBcd > 0xFFFFu) return GKC_E_FIRMWARE;
    if (expectDescLen > 0xFFFFu) return GKC_E_DESCRIPTOR;
    return GKC_OK;
}

void gkc_arm_set(gkc_arm *a, uint32_t mask, uint32_t buffers, uint32_t leaseMs, uint32_t expectBcd, uint32_t expectDescLen, uint64_t nowNs)
{
    a->mask = mask;
    a->buffers = buffers;
    a->leaseMs = leaseMs;
    a->expectBcd = expectBcd;
    a->expectDescLen = expectDescLen;
    a->deadlineNs = nowNs + (uint64_t)leaseMs * 1000000ull;
}

void gkc_arm_clear(gkc_arm *a)
{
    a->mask = 0;
    a->deadlineNs = 0;
}

uint32_t gkc_arm_live(const gkc_arm *a, uint64_t nowNs)
{
    return (a->mask != 0 && a->deadlineNs != 0 && nowNs < a->deadlineNs) ? 1u : 0u;
}

uint32_t gkc_gate(const gkc_arm *a, uint32_t slot, uint64_t nowNs, uint32_t observedBcd, uint32_t observedDescLen,
                  uint32_t terminating, uint32_t declineBuild)
{
    if (declineBuild) return GK_DECLINE_BUILD;
    if (terminating) return GK_DECLINE_TERMINATING;
    if (a->mask == 0 || a->deadlineNs == 0) return GK_DECLINE_NOT_ARMED;
    if (slot >= GK_SLOT_COUNT || (a->mask & (1u << slot)) == 0) return GK_DECLINE_NOT_LISTED;
    if (nowNs >= a->deadlineNs) return GK_DECLINE_LEASE;
    if (a->expectBcd != 0 && observedBcd != a->expectBcd) return GK_DECLINE_FIRMWARE;
    if (slot == GK_SLOT_IF1 && a->expectDescLen != 0 && observedDescLen != a->expectDescLen) return GK_DECLINE_DESCRIPTOR;
    return GK_DECLINE_NONE;
}

uint32_t gkc_hid_report_desc_len(const uint8_t *cfg, uint32_t cfgLen, uint32_t ifNumber)
{
    uint32_t i = 0;
    int inIf = 0;
    while (i + 2 <= cfgLen) {
        uint32_t len = cfg[i], type = cfg[i + 1];
        if (len < 2 || i + len > cfgLen) return 0;                               /* the bytes do not hold together */
        if (type == 4) {                                                         /* interface descriptor */
            inIf = (len >= 9 && cfg[i + 2] == ifNumber && cfg[i + 3] == 0);
        } else if (inIf && type == 0x21 && len >= 9) {                           /* HID class descriptor: bNumDescriptors at 5, then (type, wLength) pairs */
            uint32_t n = cfg[i + 5];
            for (uint32_t k = 0; k < n; k++) {
                uint32_t off = i + 6 + 3 * k;
                if (off + 3 > i + len) break;
                if (cfg[off] == 0x22) return (uint32_t)cfg[off + 1] | ((uint32_t)cfg[off + 2] << 8);
            }
        }
        i += len;
    }
    return 0;
}

/* ---------------------------------------------------------------------------------------------------------- the dedupe */

void gkc_masks_set(gkc_masks *m, uint32_t id, const uint8_t *mask32)
{
    if (id >= GK_REPORT_IDS) return;
    uint32_t any = 0;
    for (uint32_t i = 0; i < GK_PAYLOAD_BYTES; i++) {
        m->mask[id][i] = mask32[i];
        any |= mask32[i];
    }
    if (any) m->has |= (1u << id); else m->has &= ~(1u << id);
}

void gkc_dedupe_reset(gkc_dedupe *d)
{
    d->lastValid = 0;
    for (uint32_t id = 0; id < GK_REPORT_IDS; id++) {
        d->lastLen[id] = 0;
        for (uint32_t i = 0; i < GK_PAYLOAD_BYTES; i++) d->last[id][i] = 0;
    }
}

void gkc_dedupe_set_masks(gkc_dedupe *d, const gkc_masks *m)
{
    /* An ID whose mask changed forgets its last pushed report: that report was judged under another mask. */
    for (uint32_t id = 0; id < GK_REPORT_IDS; id++) {
        uint32_t bit = 1u << id;
        uint32_t differs = ((d->masks.has ^ m->has) & bit) != 0;
        for (uint32_t i = 0; !differs && (m->has & bit) && i < GK_PAYLOAD_BYTES; i++) {
            if (d->masks.mask[id][i] != m->mask[id][i]) differs = 1;
        }
        if (differs) d->lastValid &= ~bit;
    }
    d->masks = *m;
}

uint32_t gkc_dedupe_decide(gkc_dedupe *d, const uint8_t *data, uint32_t len)
{
    if (len == 0) return 1;
    uint32_t id = data[0];
    if (id >= GK_REPORT_IDS) return 1;
    uint32_t bit = 1u << id;
    if ((d->masks.has & bit) == 0) return 1;                                     /* no mask: every report of this ID matters */
    uint32_t n = len < GK_PAYLOAD_BYTES ? len : GK_PAYLOAD_BYTES;
    uint32_t differs = (d->lastValid & bit) == 0 || d->lastLen[id] != len;
    for (uint32_t i = 0; !differs && i < n; i++) {
        if (((data[i] ^ d->last[id][i]) & d->masks.mask[id][i]) != 0) differs = 1;
    }
    if (!differs) return 0;
    d->lastValid |= bit;
    d->lastLen[id] = len;
    for (uint32_t i = 0; i < GK_PAYLOAD_BYTES; i++) d->last[id][i] = i < n ? data[i] : 0;
    return 1;
}

/* -------------------------------------------------------------------------------------------------------------- the push */

static void put_payload(uint64_t *w, const uint8_t *data, uint32_t len)
{
    uint32_t n = len < GK_PAYLOAD_BYTES ? len : GK_PAYLOAD_BYTES;
    for (uint32_t i = 0; i < 4; i++) w[i] = 0;
    for (uint32_t i = 0; i < n; i++) w[i >> 3] |= (uint64_t)data[i] << (8u * (i & 7u));
}

void gkc_push_pack(uint64_t words[GKC_PUSH_WORDS], uint32_t slot, uint32_t reportId, uint32_t len, uint32_t flags,
                   uint64_t seq, uint64_t arrivalTicks, uint64_t nonce, const uint8_t *data)
{
    uint64_t l = len > 0xFFFFu ? 0xFFFFu : len;
    words[0] = (uint64_t)(slot & 0xFFu) | ((uint64_t)(reportId & 0xFFu) << 8) | (l << 16) | ((uint64_t)(flags & 0xFFFFu) << 32);
    words[1] = seq;
    words[2] = arrivalTicks;
    words[3] = nonce;
    put_payload(&words[4], data, len);
}

/* ---------------------------------------------------------------------------------------------------------- the snapshot */

static void entry_write(gkc_snap_entry *e, const uint64_t v[8])
{
    uint32_t l = GKC_LOAD(e->lock);
    GKC_STORE(e->lock, l + 1u);                                                  /* odd: the writer is inside */
    __atomic_thread_fence(__ATOMIC_RELEASE);
    for (uint32_t i = 0; i < 8; i++) GKC_STORE(e->w[i], v[i]);
    __atomic_store_n(&e->lock, l + 2u, __ATOMIC_RELEASE);
}

void gkc_snap_clear(gkc_snap *s)
{
    uint64_t zero[8] = {0, 0, 0, 0, 0, 0, 0, 0};
    for (uint32_t id = 0; id < GK_REPORT_IDS; id++) entry_write(&s->e[id], zero);
}

uint64_t gkc_snap_record(gkc_snap *s, uint32_t reportId, const uint8_t *data, uint32_t len, uint64_t arrivalTicks)
{
    uint64_t seq = GKC_LOAD(s->seq) + 1u;
    if (reportId < GK_REPORT_IDS) {
        uint64_t v[8];
        uint64_t l = len > 0xFFFFu ? 0xFFFFu : len;
        v[0] = 1u | ((uint64_t)(reportId & 0xFFu) << 8) | (l << 16);
        v[1] = seq;
        v[2] = arrivalTicks;
        v[3] = 0;
        put_payload(&v[4], data, len);
        entry_write(&s->e[reportId], v);
    }
    __atomic_store_n(&s->seq, seq, __ATOMIC_RELEASE);                            /* published after the entry: an entry is never older than the sequence */
    return seq;
}

static void put_le(uint8_t *b, uint32_t off, uint64_t v, uint32_t n)
{
    for (uint32_t i = 0; i < n; i++) b[off + i] = (uint8_t)(v >> (8u * i));
}

uint32_t gkc_snap_pack(const gkc_snap *snaps, uint32_t count, uint64_t nonce, uint8_t *out)
{
    uint32_t total = GK_SNAP_HEADER_SIZE + count * GK_SNAP_SLOT_SIZE;
    for (uint32_t i = 0; i < total; i++) out[i] = 0;
    uint32_t torn = 0;
    for (uint32_t sl = 0; sl < count; sl++) {
        const gkc_snap *s = &snaps[sl];
        uint32_t base = GK_SNAP_HEADER_SIZE + sl * GK_SNAP_SLOT_SIZE;
        put_le(out, base + GK_SNAP_SLOT_OFF_SEQ, __atomic_load_n(&s->seq, __ATOMIC_ACQUIRE), 8);
        for (uint32_t id = 0; id < GK_REPORT_IDS; id++) {
            const gkc_snap_entry *e = &s->e[id];
            uint64_t v[8];
            uint32_t settled = 0;
            for (uint32_t tries = 0; tries < 8 && !settled; tries++) {
                uint32_t l1 = __atomic_load_n(&e->lock, __ATOMIC_ACQUIRE);
                if (l1 & 1u) continue;
                for (uint32_t i = 0; i < 8; i++) v[i] = GKC_LOAD(e->w[i]);
                __atomic_thread_fence(__ATOMIC_ACQUIRE);
                if (GKC_LOAD(e->lock) == l1) settled = 1;
            }
            if (!settled) { torn++; continue; }
            uint32_t o = base + GK_SNAP_SLOT_HEADER + id * GK_SNAP_ENTRY_SIZE;
            for (uint32_t i = 0; i < 8; i++) put_le(out, o + 8u * i, v[i], 8);
        }
    }
    put_le(out, GK_SNAP_OFF_VERSION, GK_SNAP_VERSION, 2);
    put_le(out, GK_SNAP_OFF_SIZE, total, 2);
    put_le(out, GK_SNAP_OFF_SLOT_COUNT, count, 4);
    put_le(out, GK_SNAP_OFF_SLOT_STRIDE, GK_SNAP_SLOT_SIZE, 4);
    put_le(out, GK_SNAP_OFF_ENTRY_COUNT, GK_REPORT_IDS, 4);
    put_le(out, GK_SNAP_OFF_ENTRY_SIZE, GK_SNAP_ENTRY_SIZE, 4);
    put_le(out, GK_SNAP_OFF_TORN, torn, 4);
    put_le(out, GK_SNAP_OFF_NONCE, nonce, 8);
    return torn;
}

/* ---------------------------------------------------------------------------------------------------------- the error rule */

uint32_t gkc_status_is_link_gone(int32_t status)
{
    uint32_t u = (uint32_t)status;
    return (u == GKC_IORETURN_ABORTED || u == GKC_IORETURN_NOT_RESPONDING || u == GKC_IORETURN_NO_DEVICE
            || u == GKC_IORETURN_NOT_READY || u == GKC_IORETURN_OFFLINE) ? 1u : 0u;
}

uint32_t gkc_read_outcome(int32_t status, uint32_t ownStop, uint32_t powered, uint32_t consecutive, uint32_t *newConsecutive)
{
    uint32_t run = consecutive;
    uint32_t action;
    if (ownStop) {
        action = GKC_READ_NONE;
    } else if ((uint32_t)status == GKC_IORETURN_SUCCESS) {
        run = 0;
        action = GKC_READ_RESUBMIT;
    } else if (!powered || gkc_status_is_link_gone(status)) {
        action = GKC_READ_CUT;
    } else {
        if (run < 0xFFFFFFFFu) run++;
        action = run >= GK_MAX_CONSECUTIVE_ERRORS ? GKC_READ_STALL : GKC_READ_RETRY;
    }
    if (newConsecutive) *newConsecutive = run;
    return action;
}
