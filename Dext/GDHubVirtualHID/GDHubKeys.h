// The receiver-keys driver (docs/plans/omega-keys-driver-plan.md, K1b: K1's checks inside GDHub's own driver, the first slice of K2's driver part;
// docs/plans/omega-mapping-driver-plan.md, Q9...Q19). Files: GDHubKeysRoot, GDHubKeysUserClient, GDHubReceiverKeys, GDHubKeysState and
// GDHubKeysProtocol.h. They run in a SECOND driver process of this bundle (IOUserServerName `<bundle id>.keys`), apart from the virtual pad, keyboard,
// mouse and the Envision's tap, whose code and personalities they do not touch.
//
// It READS only. When the engine has armed it, it claims USB interface 1 and interface 5 of the Omega's receiver (1B1C:3A2A, configuration 1) and
// reads each interface's interrupt IN endpoint, and nothing else: no OUT pipe, no device request, no clear-stall, no alternate setting, no SET_IDLE,
// no SET_PROTOCOL, no GET_DESCRIPTOR (the configuration descriptor comes from the host's cached copy: no bus traffic). It starts disarmed in every
// process, so a driver that was just launched leaves both interfaces to Apple's driver, exactly as without GDHub.
#pragma once
#include <DriverKit/DriverKit.h>
#include <USBDriverKit/USBDriverKit.h>
#include <os/log.h>
#include <string.h>
#include <time.h>
#include "GDHubInternal.h"          // GDHUB_TEAM_ID, GDHUB_APP_ID (the user client's check), GDHUB_DEXT_BUILD, GDHUB_DEV_TERMINATE
#include "GDHubKeysProtocol.h"

#define GK_MAX_CONSECUTIVE_ERRORS   8      // errors in a row after which the interface stops resubmitting (there is no clear-stall to try)
#define GK_ERROR_EVENTS_MAX         4      // IO errors written to the event ring per interface (the counters keep counting)

// Set by GCC_PREPROCESSOR_DEFINITIONS = GDHUB_KEYS_DECLINE=$(GDHUB_KEYS_DECLINE) (project.yml; scripts/build-xcode.sh --keys-decline sets it to 1).
#ifndef GDHUB_KEYS_DECLINE
#define GDHUB_KEYS_DECLINE          0      // 1: every interface Start declines. The rollback of Plan K (a build, not a switch)
#endif

// Dext log lines are live-only and cut at about 256 characters: keep every line short. Never used on the packet path.
#define GKLog(fmt, ...) os_log(OS_LOG_DEFAULT, "GDHubKeys: build=%u pid=%d " fmt, (unsigned)GDHUB_DEXT_BUILD, (int)getpid(), ##__VA_ARGS__)

#define GK_ALOAD(x)         __atomic_load_n(&(x), __ATOMIC_RELAXED)
#define GK_ASTORE(x, v)     __atomic_store_n(&(x), (v), __ATOMIC_RELAXED)

class GDHubKeysRoot; class GDHubReceiverKeys; class GDHubKeysUserClient;

// One interface slot of the process-global state: the wire struct (what status copies), a seqlock around it, and the service
// that holds the slot (not retained; set under the lock at Start, cleared at Stop).
struct GKSlot {
    uint32_t seq;               // even = stable. The slot's service is the only writer (its default queue); status reads under the seqlock
    gk_iface_wire w;
    OSObject * svc;
};

// Process-global state of the keys process. Zero at load; every field is atomic or written by one queue only (see each user).
struct GKProcess {
    uint32_t armed, armBuffers, terminating, powered;
    uint32_t rootStarts, rootStops;
    uint64_t nonce, armNs;
    uint32_t evCount;
    gk_event ring[GK_EVENT_CAP];
    IOLock * lock;              // guards GKSlot::svc only; created by the root
    GKSlot slot[GK_SLOT_COUNT];
};
extern GKProcess gGK;

void     gk_init_once(void);                                               // lock, nonce (the root's Start)
void     gk_event_add(uint16_t kind, uint16_t iface, uint32_t arg);        // any queue, no allocation, no log
uint32_t gk_gate(void);                                                    // 0 = claim; else GK_DECLINE_*
void     gk_slot_write_begin(GKSlot * s);                                  // the slot's service only
void     gk_slot_write_end(GKSlot * s);
void     gk_register_service(uint32_t slot, OSObject * svc);
void     gk_unregister_service(uint32_t slot, OSObject * svc);
void     gk_terminate_services(void);                                      // selector terminate: interface services end (asynchronously)
void     gk_build_status(uint8_t * buf);                                   // GK_STATUS_SIZE bytes; a short-lived inconsistency between fields is tolerated
uint64_t gk_timebase_ns(uint64_t ticks);
