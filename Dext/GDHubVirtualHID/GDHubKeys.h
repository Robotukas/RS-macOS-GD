// The receiver-keys driver (docs/plans/omega-keys-driver-plan.md, K1b: K1's checks inside GDHub's own driver; K2b: it passes the keys on;
// docs/plans/omega-mapping-driver-plan.md, Q9...Q19). Files: GDHubKeysRoot, GDHubKeysUserClient, GDHubReceiverKeys, GDHubKeysState and
// Core/GDHubKeysProtocol.h + Core/GDHubKeysCore (the DriverKit-free decisions). They run in a SECOND driver process of this bundle (IOUserServerName
// `<bundle id>.keys`), apart from the virtual pad, keyboard, mouse and the Envision's tap, whose code and personalities they do not touch.
//
// It READS only. When the engine has armed it (an arm is a lease the engine renews), it claims USB interface 1 (and, only when the arm lists it,
// interface 5) of the Omega's receiver (1B1C:3A2A, configuration 1) and reads each interface's interrupt IN endpoint, and nothing else: no OUT pipe,
// no device request, no clear-stall, no alternate setting, no SET_IDLE, no SET_PROTOCOL, no GET_DESCRIPTOR (the descriptors come from the host's
// cached copies: no bus traffic). It starts disarmed in every process, so a driver that was just launched leaves both interfaces to Apple's driver,
// exactly as without GDHub.
#pragma once
#include <DriverKit/DriverKit.h>
#include <USBDriverKit/USBDriverKit.h>
#include <os/log.h>
#include <string.h>
#include <time.h>
#include "GDHubInternal.h"          // GDHUB_TEAM_ID, GDHUB_APP_ID (the user client's check), GDHUB_DEXT_BUILD, GDHUB_DEV_TERMINATE
#include "Core/GDHubKeysProtocol.h"
#include "Core/GDHubKeysCore.h"

#define GK_ERROR_EVENTS_MAX         4      // IO errors (and cut reads) written to the event ring per interface (the counters keep counting)

// Set by GCC_PREPROCESSOR_DEFINITIONS = GDHUB_KEYS_DECLINE=$(GDHUB_KEYS_DECLINE) (project.yml; scripts/build-xcode.sh --keys-decline sets it to 1).
#ifndef GDHUB_KEYS_DECLINE
#define GDHUB_KEYS_DECLINE          0      // 1: every interface Start declines. The rollback of Plan K (a build, not a switch)
#endif

// Dext log lines are live-only and cut at about 256 characters: keep every line short. Never used on the packet path.
#define GKLog(fmt, ...) os_log(OS_LOG_DEFAULT, "GDHubKeys: build=%u pid=%d " fmt, (unsigned)GDHUB_DEXT_BUILD, (int)getpid(), ##__VA_ARGS__)

// Counters have ONE writer (the interface service's own queue): a relaxed load and a relaxed store, no read-modify-write instruction. Status reads them
// with relaxed loads and no lock; two fields may differ by one read.
#define GK_ALOAD(x)         __atomic_load_n(&(x), __ATOMIC_RELAXED)
#define GK_ASTORE(x, v)     __atomic_store_n(&(x), (v), __ATOMIC_RELAXED)
#define GK_ADD(x, n)        GK_ASTORE(x, GK_ALOAD(x) + (n))
#define GK_INC(x)           GK_ADD(x, 1)

class GDHubKeysRoot; class GDHubReceiverKeys; class GDHubKeysUserClient;

// One interface slot of the process-global state: the wire struct (what status copies) and the service that holds the slot (not retained; set under the
// lock at Start, cleared at Stop).
struct GKSlot {
    gk_iface_wire w;
    OSObject * svc;             // guarded by gGK.lock
};

// What a Start takes from the process state under the lock, in one step with registering itself: the feed (+1 on each) and the masks.
struct GKFeedCopy {
    IOUserClient * uc;
    OSAction * action;
    gkc_masks masks;
};

// What reaches an interface service's own queue from other queues (gk_service_poke; the service runs them in a DispatchAsync block).
#define GK_POKE_FEED        1u      // take the current feed from the process state
#define GK_POKE_MASKS       2u      // take the current masks
#define GK_POKE_KICK        4u      // clear the stall and the error run, submit every read that is not in flight
#define GK_POKE_POWER       8u      // power came back: submit the reads that were cut

// Process-global state of the keys process. Zero at load; every field is atomic, guarded by `lock`, or written by one queue only (see each user).
struct GKProcess {
    uint32_t terminating, powered;
    uint32_t rootStarts, rootStops;
    uint64_t nonce, armNs;
    uint32_t evCount;
    gk_event ring[GK_EVENT_CAP];
    IOLock * lock;              // guards arm, feedUC/feedAction, masks and GKSlot::svc; created by the root. Never taken on the packet path
    gkc_arm arm;                // under lock
    IOUserClient * feedUC;      // under lock: the user client of the registered feed (+1), with its completion (+1)
    OSAction * feedAction;
    gkc_masks masks[GK_SLOT_COUNT];   // under lock: what the engine asked for; each service copies them at Start and on a poke
    gkc_snap snap[GK_SLOT_COUNT];     // the snapshot: written by the slot's service queue only, read by the user client under per-entry seqlocks
    GKSlot slot[GK_SLOT_COUNT];
};
extern GKProcess gGK;

void     gk_init_once(void);                                               // lock, nonce (the root's Start)
void     gk_event_add(uint16_t kind, uint16_t iface, uint32_t arg);        // any queue, no allocation, no log
uint64_t gk_timebase_ns(uint64_t ticks);
uint64_t gk_uptime_ns(void);                                               // mach_absolute_time as nanoseconds (the clock of the lease)

// The gate (Start): the arm is copied under the lock and judged by gkc_gate. `armOut` gets the arm that was judged. 0 = claim; else GK_DECLINE_*.
uint32_t gk_gate(uint32_t slot, uint32_t observedBcd, uint32_t observedDescLen, gkc_arm * armOut);
void     gk_register_service(uint32_t slot, OSObject * svc, GKFeedCopy * out);   // sets the slot's service and copies feed and masks in one step
void     gk_copy_state(uint32_t slot, GKFeedCopy * out);                   // the current feed (+1 on each) and the slot's masks, under the lock
bool     gk_unregister_service(uint32_t slot, OSObject * svc);             // true if `svc` was the slot's service (a late Stop of an older instance gets false)
bool     gk_slot_listed(uint32_t slot);                                    // the current arm lists this slot (any lease state): the firmware is read only then
void     gk_terminate_services(void);                                      // selector terminate: interface services end (asynchronously)
void     gk_build_status(uint8_t * buf);                                   // GK_STATUS_SIZE bytes; a short-lived inconsistency between fields is tolerated
void     gk_build_snapshot(uint8_t * buf);                                 // GK_SNAP_SIZE bytes

// The user client's selectors (GDHubKeysUserClient.cpp calls these; none runs on the packet path).
uint32_t gk_arm(uint32_t mask, uint32_t buffers, uint32_t leaseMs, uint32_t bcd, uint32_t descLen);   // arm or renew; returns the mask armed
void     gk_disarm(void);
void     gk_feed_set(IOUserClient * uc, OSAction * action);                // replaces the feed (retains both) and tells the services
void     gk_feed_end(IOUserClient * uc);                                   // the feed ends if `uc` is its user client; the services drop it
void     gk_set_masks(uint32_t slot, uint32_t reportId, const uint8_t * mask32);
uint32_t gk_kick(uint32_t slotMask);                                       // returns the mask of slots that had a service
// Defined in GDHubReceiverKeys.cpp: runs `what` (GK_POKE_*) on that service's own queue. The caller holds a reference on `svc`.
void     gk_service_poke(OSObject * svc, uint32_t what);
