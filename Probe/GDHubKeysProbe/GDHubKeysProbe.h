// K1 keys probe dext (docs/plans/omega-keys-driver-plan.md, K1; docs/plans/omega-mapping-driver-plan.md, Q9...Q19). THROWAWAY: deleted
// after K1, like the Envision's T0 probe. It is a separate dext (com.interlinked.gdhub.KeysProbe) built only by
// `scripts/build-xcode.sh --probe`; GDHub's own driver (Dext/GDHubVirtualHID) is never touched by it.
//
// It READS only. It may claim USB interface 1 and interface 5 of the Omega's receiver (1B1C:3A2A, configuration 1) and read each
// interface's interrupt IN endpoint, and nothing else: no OUT pipe, no device request, no clear-stall, no alternate setting, no SET_IDLE,
// no SET_PROTOCOL, no GET_DESCRIPTOR (the configuration descriptor comes from the host's cached copy: no bus traffic).
#pragma once
#include <DriverKit/DriverKit.h>
#include <USBDriverKit/USBDriverKit.h>
#include <os/log.h>
#include <string.h>
#include <time.h>
#include "GDHubKeysProbeProtocol.h"

#define KP_TEAM_ID                  "79XF6HYX8A"
#define KP_APP_ID                   KP_TEAM_ID ".com.interlinked.gdhub"
#define KP_MAX_CONSECUTIVE_ERRORS   8      // errors in a row after which the interface stops resubmitting (there is no clear-stall to try)
#define KP_ERROR_EVENTS_MAX         4      // IO errors written to the event ring per interface (the counters keep counting)

// Set by GCC_PREPROCESSOR_DEFINITIONS = KEYS_PROBE_BUILD=$(KEYS_PROBE_BUILD) KEYS_PROBE_DECLINE=$(KEYS_PROBE_DECLINE).
#ifndef KEYS_PROBE_BUILD
#define KEYS_PROBE_BUILD            0
#endif
#ifndef KEYS_PROBE_DECLINE
#define KEYS_PROBE_DECLINE          0      // 1: every interface Start declines (Q4 without the gate)
#endif

// Dext log lines are live-only and cut at about 256 characters: keep every line short. Never used on the packet path.
#define KPLog(fmt, ...) os_log(OS_LOG_DEFAULT, "GDHubKeysProbe: build=%u pid=%d " fmt, (unsigned)KEYS_PROBE_BUILD, (int)getpid(), ##__VA_ARGS__)

#define KP_ALOAD(x)         __atomic_load_n(&(x), __ATOMIC_RELAXED)
#define KP_ASTORE(x, v)     __atomic_store_n(&(x), (v), __ATOMIC_RELAXED)

class GDHubKeysProbeRoot; class GDHubKeysProbeSecond; class GDHubKeysProbeInterface; class GDHubKeysProbeUserClient;

// One interface slot of the process-global state: the wire struct (what status copies), a seqlock around it, and the service
// that holds the slot (not retained; set under the lock at Start, cleared at Stop).
struct KPSlot {
    uint32_t seq;               // even = stable. The slot's service is the only writer (its default queue); status reads under the seqlock
    kp_iface_wire w;
    OSObject * svc;
};

// Process-global state. Zero at load; every field is atomic or written by one queue only (see each user).
struct KPProcess {
    uint32_t armed, armBuffers, terminating, powered;
    uint32_t rootStarts, rootStops;
    uint64_t nonce, armNs;
    uint32_t evCount;
    kp_event ring[KP_EVENT_CAP];
    IOLock * lock;              // guards KPSlot::svc only; created by the first root
    KPSlot slot[KP_SLOT_COUNT];
};
extern KPProcess gKP;

void     kp_init_once(void);                                               // lock, nonce (first root's Start)
void     kp_event_add(uint16_t kind, uint16_t iface, uint32_t arg);        // any queue, no allocation, no log
uint32_t kp_gate(void);                                                    // 0 = claim; else KP_DECLINE_*
void     kp_slot_write_begin(KPSlot * s);                                  // the slot's service only
void     kp_slot_write_end(KPSlot * s);
void     kp_register_service(uint32_t slot, OSObject * svc);
void     kp_unregister_service(uint32_t slot, OSObject * svc);
void     kp_terminate_services(void);                                      // selector terminate: interface services end (asynchronously)
void     kp_build_status(uint8_t * buf, uint32_t role);                    // KP_STATUS_SIZE bytes; a short-lived inconsistency between fields is tolerated
uint64_t kp_timebase_ns(uint64_t ticks);
