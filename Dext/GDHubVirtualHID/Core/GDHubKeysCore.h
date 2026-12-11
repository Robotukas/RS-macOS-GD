/*
 * GDHubKeysCore: the DriverKit-free decisions of the receiver-keys driver (docs/plans/omega-keys-driver-plan.md, K2a). Plain C99 over <stdint.h>
 * and compiler atomic builtins; no libc calls, no allocation, no locks. Compiled into the dext and into SwiftPM's GDHubDextCore, where
 * Tests/GDHubTests/DextKeysCoreTests.swift drives it.
 *
 *   1. The gate: may an interface Start claim? (the arm, its lease, the receiver's firmware and descriptor)
 *   2. The touch dedupe: which reports of interface 1 matter (a per-report-ID mask of significant bytes).
 *   3. Push packing: the 8 words handed to the engine's feed.
 *   4. The snapshot: the last pushed report per ID, one single writer, read through a short seqlock per entry.
 *   5. The read-error rule (D4): what a finished read means (resubmit, cut, retry, stalled).
 *
 * The read path (a completion) uses 2 to 5 only and so allocates nothing, takes no lock, logs nothing and reads no clock.
 */
#ifndef GDHubKeysCore_h
#define GDHubKeysCore_h

#include <stddef.h>
#include <stdint.h>
#include "GDHubKeysProtocol.h"

#ifdef __cplusplus
extern "C" {
#endif

/* ---------------------------------------------------------------------------------------------------------------
 * 1. The gate
 */

/* The arm: written by the user client (under the driver's lock), read at each Start. */
typedef struct gkc_arm {
    uint32_t mask;            /* interfaces armed, one bit per slot (GK_MASK_*); 0 = not armed */
    uint32_t buffers;         /* reads in flight per interface, 1...GK_MAX_BUFFERS */
    uint32_t leaseMs;         /* the lease the last arm asked for (for the status) */
    uint32_t expectBcd;       /* the receiver's bcdDevice it must have; 0 = not checked */
    uint32_t expectDescLen;   /* interface 1's HID report descriptor length it must have; 0 = not checked */
    uint32_t pad;
    uint64_t deadlineNs;      /* uptime in ns when the lease runs out; 0 = not armed */
} gkc_arm;

#define GKC_OK              0
#define GKC_E_MASK          1   /* mask 0 or a bit that is no slot */
#define GKC_E_BUFFERS       2   /* not 1...GK_MAX_BUFFERS */
#define GKC_E_LEASE         3   /* not 1...GK_LEASE_MAX_MS */
#define GKC_E_FIRMWARE      4   /* not a 16-bit value */
#define GKC_E_DESCRIPTOR    5   /* not a 16-bit value */

/* Checks an arm request. GKC_OK or the first GKC_E_* that applies. */
uint32_t gkc_arm_validate(uint32_t mask, uint32_t buffers, uint32_t leaseMs, uint32_t expectBcd, uint32_t expectDescLen);
/* Sets the arm (the request must have been validated): the deadline is nowNs + leaseMs. Calling it again renews the lease. */
void     gkc_arm_set(gkc_arm *a, uint32_t mask, uint32_t buffers, uint32_t leaseMs, uint32_t expectBcd, uint32_t expectDescLen, uint64_t nowNs);
void     gkc_arm_clear(gkc_arm *a);
/* 1 while an arm is live: a mask and a deadline that has not been reached. */
uint32_t gkc_arm_live(const gkc_arm *a, uint64_t nowNs);

/* May this interface's Start claim? GK_DECLINE_NONE, or the first reason that applies, in this order: decline build, terminating, not armed,
 * interface not listed, lease run out (nowNs >= deadline: exactly at the deadline is expired), firmware (observedBcd differs from a non-zero
 * expectBcd), descriptor (slot 0 only: observedDescLen differs from a non-zero expectDescLen). */
uint32_t gkc_gate(const gkc_arm *a, uint32_t slot, uint64_t nowNs, uint32_t observedBcd, uint32_t observedDescLen,
                  uint32_t terminating, uint32_t declineBuild);

/* The length of the HID report descriptor (the 0x22 entry of the class descriptor 0x21) that follows interface `ifNumber`, alternate setting 0, in a raw
 * configuration descriptor of `cfgLen` bytes. 0 when there is none or the bytes do not hold together. */
uint32_t gkc_hid_report_desc_len(const uint8_t *cfg, uint32_t cfgLen, uint32_t ifNumber);

/* ---------------------------------------------------------------------------------------------------------------
 * 2. The touch dedupe (interface 1 only)
 */

typedef struct gkc_masks {
    uint32_t has;                                         /* bit per report ID with a mask */
    uint8_t  mask[GK_REPORT_IDS][GK_PAYLOAD_BYTES];       /* bits that count; byte i of a report is byte i of its mask (byte 0 is the report ID) */
} gkc_masks;

typedef struct gkc_dedupe {
    gkc_masks masks;
    uint32_t  lastValid;                                  /* bit per report ID with a last pushed report */
    uint32_t  lastLen[GK_REPORT_IDS];
    uint8_t   last[GK_REPORT_IDS][GK_PAYLOAD_BYTES];
} gkc_dedupe;

/* A mask of 32 bytes for one report ID (ids >= GK_REPORT_IDS are ignored); all zero removes it. */
void gkc_masks_set(gkc_masks *m, uint32_t id, const uint8_t *mask32);
void gkc_dedupe_reset(gkc_dedupe *d);                     /* forgets the last pushed reports (the masks stay): the next report of every ID pushes */
/* Takes the masks over; an ID whose mask changed forgets its last pushed report (so its next report pushes). */
void gkc_dedupe_set_masks(gkc_dedupe *d, const gkc_masks *m);
/* Does this report matter? 1 = push it (and it is recorded as the last pushed of its ID), 0 = skip it. No mask for an ID: every report of it is
 * pushed. With a mask: pushed when there is no last pushed report of the ID yet, the length differs, or a byte differs under the mask (the first 32
 * bytes are compared). IDs >= GK_REPORT_IDS and empty reports are always pushed (and never recorded). */
uint32_t gkc_dedupe_decide(gkc_dedupe *d, const uint8_t *data, uint32_t len);

/* ---------------------------------------------------------------------------------------------------------------
 * 3. Push packing
 */

/* The 8 words of GDHubKeysProtocol.h. `data` is the report (its first min(len, 32) bytes are used). */
void gkc_push_pack(uint64_t words[GKC_PUSH_WORDS], uint32_t slot, uint32_t reportId, uint32_t len, uint32_t flags,
                   uint64_t seq, uint64_t arrivalTicks, uint64_t nonce, const uint8_t *data);

/* ---------------------------------------------------------------------------------------------------------------
 * 4. The snapshot
 */

typedef struct gkc_snap_entry {
    uint32_t lock;            /* seqlock: odd while the writer is inside */
    uint32_t pad;
    uint64_t w[8];            /* the wire entry (GK_SNAP_ENTRY_*): w0 valid|id|len, w1 push seq, w2 arrival, w3 0, w4...w7 data */
} gkc_snap_entry;

typedef struct gkc_snap {
    uint64_t       seq;       /* the slot's push sequence */
    gkc_snap_entry e[GK_REPORT_IDS];
} gkc_snap;

/* Forgets every entry (the sequence stays). Single writer, like the rest. */
void     gkc_snap_clear(gkc_snap *s);
/* Records one pushed report: the sequence goes up by one (that is the push's sequence, returned); the report enters the snapshot unless its ID is
 * >= GK_REPORT_IDS. Single writer. */
uint64_t gkc_snap_record(gkc_snap *s, uint32_t reportId, const uint8_t *data, uint32_t len, uint64_t arrivalTicks);
/* The snapshot structure of GK_SEL_SNAPSHOT for `count` slots (an array of gkc_snap) into `out`, which holds GK_SNAP_HEADER_SIZE + count *
 * GK_SNAP_SLOT_SIZE bytes. Readers may run on any thread: each entry is read under its seqlock and retried; an entry that never settles is left empty.
 * Returns the number of such entries. */
uint32_t gkc_snap_pack(const gkc_snap *snaps, uint32_t count, uint64_t nonce, uint8_t *out);

/* ---------------------------------------------------------------------------------------------------------------
 * 5. The read-error rule (D4)
 */

/* IOReturn values as plain numbers (IOReturn.h: sys_iokit | sub_iokit_common | code); a test pins them. */
#define GKC_IORETURN_SUCCESS        0x00000000u
#define GKC_IORETURN_NO_DEVICE      0xE00002C0u   /* kIOReturnNoDevice */
#define GKC_IORETURN_OFFLINE        0xE00002D7u   /* kIOReturnOffline */
#define GKC_IORETURN_NOT_READY      0xE00002D8u   /* kIOReturnNotReady */
#define GKC_IORETURN_ABORTED        0xE00002EBu   /* kIOReturnAborted */
#define GKC_IORETURN_NOT_RESPONDING 0xE00002EDu   /* kIOReturnNotResponding */

#define GKC_READ_RESUBMIT   1   /* success: submit the buffer again; the run of errors is 0 */
#define GKC_READ_NONE       2   /* the driver's own Stop ended the read: nothing */
#define GKC_READ_CUT        3   /* the link or the power went away: not resubmitted now, counted apart, never a fault */
#define GKC_READ_RETRY      4   /* any other error: submit again (the run of errors goes up) */
#define GKC_READ_STALL      5   /* GK_MAX_CONSECUTIVE_ERRORS in a row: reads stop; the status says so; a kick or a power-on starts them again, a good read clears it */

/* 1 when `status` means the link or the power went away (aborted, not responding, no device, not ready, offline). */
uint32_t gkc_status_is_link_gone(int32_t status);
/* What a finished read means. `ownStop`: the driver's Stop is in progress. `powered`: the Mac is not going to sleep. `consecutive`: the run of errors
 * so far; the new run goes to *newConsecutive (success 0; a cut or a stop leaves it). Errors while not powered are cut. */
uint32_t gkc_read_outcome(int32_t status, uint32_t ownStop, uint32_t powered, uint32_t consecutive, uint32_t *newConsecutive);

#ifdef __cplusplus
}
#endif
#endif
