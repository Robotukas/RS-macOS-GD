#ifndef GDHubKeysProtocol_h
#define GDHubKeysProtocol_h
// Wire contract GDHub <-> the keys root of GDHub's own driver (docs/plans/omega-keys-driver-plan.md: K1b made it, K2a/K2b made protocol 2).
// The keys root runs in a second driver process of com.interlinked.gdhub.VirtualHID (server name `<bundle id>.keys`), apart from the virtual pad.
// Little-endian, fixed offsets; the Swift mirror is Sources/GDHub/Output/VirtualHID/KeysProbeProtocol.swift and KeysProbeProtocolTests pins the two to
// each other. Plain C so both sides can read it, and so the DriverKit-free core (GDHubKeysCore) can use the same numbers: this file lives in Core/.
// There is no crash selector, here or anywhere in Dext/ (the owner allowed a crash of the throwaway probe only, which no longer exists).
#include <stdint.h>

#define GK_PROTOCOL_VERSION     2
#define GK_USERCLIENT_TYPE      0

// Selectors. The Team ID check runs inside `hello`; every other selector needs a passed hello.
#define GK_SEL_HELLO            0   // scalars in: protocol version (any value: hello is the one selector that works with every version). out: protocol, build, pid, nonce
#define GK_SEL_ARM              1   // scalars in: interface mask, buffers (1...4), lease ms (1...10000), expected bcdDevice (0 = not checked),
                                    //   expected interface-1 report descriptor length (0 = not checked). out: the mask now armed.
                                    //   Calling it again renews the lease (deadline = now + lease). Only a Start after it claims, until the lease runs out
#define GK_SEL_DISARM           2   // no arguments. Mask 0, deadline 0: the next Start declines. Nothing that is already claimed is let go
#define GK_SEL_STATUS           3   // structure out: GK_STATUS_SIZE bytes (layout below)
#define GK_SEL_TERMINATE        4   // no arguments; only in a build with GDHUB_DEV_TERMINATE (as the main driver's devTerminate). Interface services, then the root, end.
                                    //   THE NUMBER 4 STAYS FOREVER, and the driver lets it through for an authorized caller (the Team ID check of hello passed) whatever
                                    //   protocol version that caller asked for, so a newer or older app can always end this process before a driver update
#define GK_SEL_REGISTER_FEED    5   // async (the caller's completion is stored; a new one replaces the old; the feed ends when that user client stops).
                                    //   Each pushed report arrives as the 8 async words of GKC_PUSH_* (below)
#define GK_SEL_SET_MASKS        6   // scalars in: slot, report ID (0...7), mask bytes 0...7, 8...15, 16...23, 24...31 (little-endian words; all zero removes the mask)
#define GK_SEL_SNAPSHOT         7   // structure out: GK_SNAP_SIZE bytes (layout below): the last pushed report of every ID, every slot
#define GK_SEL_KICK             8   // scalars in: slot mask. Reads only: on each claimed interface's own queue clear the stall, reset the error run and
                                    //   submit every read that is not already in flight. out: the mask of slots that had a service
#define GK_SEL_COUNT            9

#define GK_MAX_BUFFERS          4
#define GK_LEASE_MAX_MS         10000   // an arm is a lease: the longest one the driver accepts (whoever armed renews it every 2 s)

// Interface slots: the personality that matched. Slot 0 = interface 1 (keys, touch, consumer), slot 1 = interface 5 (Xbox protocol).
#define GK_SLOT_IF1             0
#define GK_SLOT_IF5             1
#define GK_SLOT_COUNT           2
#define GK_MASK_IF1             1u      // the arm's interface mask: one bit per slot
#define GK_MASK_IF5             2u
#define GK_MASK_ALL             3u

// Report IDs the core keeps state for (dedupe, snapshot): byte 0 of a packet on interface 1, 0...7. Higher IDs are always pushed and not in the snapshot.
#define GK_REPORT_IDS           8
#define GK_PAYLOAD_BYTES        32      // the part of a report a push, a snapshot entry and a mask carry

// Why a Start declined (gk_iface_wire.lastDecline). The order of the gate's checks is the order of these codes' meaning in GDHubKeysCore.c.
#define GK_DECLINE_NONE         0
#define GK_DECLINE_BUILD        1   // a GDHUB_KEYS_DECLINE=1 build declines always
#define GK_DECLINE_NOT_ARMED    2
#define GK_DECLINE_TERMINATING  3
#define GK_DECLINE_PROVIDER     4   // the provider is not an IOUSBHostInterface
#define GK_DECLINE_SETUP        5   // descriptor, pipe, buffers or action could not be made
#define GK_DECLINE_NO_ENDPOINT  6   // no interrupt IN endpoint in the interface descriptor
#define GK_DECLINE_OPEN         7   // Open of the interface failed
#define GK_DECLINE_NOT_LISTED   8   // armed, but not for this interface
#define GK_DECLINE_LEASE        9   // the lease ran out before this Start
#define GK_DECLINE_FIRMWARE     10  // the receiver's bcdDevice is not the armed one
#define GK_DECLINE_DESCRIPTOR   11  // interface 1's HID report descriptor is not the armed length

// Event kinds (gk_event.kind). `iface` is the slot or 0xFFFF; `arg` is described per kind.
#define GK_EV_ROOT_START        1   // arg = 0
#define GK_EV_ROOT_STOP         2   // arg = 0
#define GK_EV_IF_CLAIMED        3   // arg = bInterfaceNumber
#define GK_EV_IF_DECLINED       4   // arg = GK_DECLINE_*
#define GK_EV_IF_STOP           5   // arg = 1 if it had claimed the interface
#define GK_EV_POWER             6   // arg = powerFlags
#define GK_EV_OPEN_FAILED       7   // arg = IOReturn
#define GK_EV_FIRST_PACKET      8   // arg = length
#define GK_EV_IO_ERROR          9   // arg = IOReturn (the first few only)
#define GK_EV_STALLED           10  // resubmission stopped after too many errors in a row; arg = IOReturn of the last
#define GK_EV_ARMED             11  // arg = interface mask. Only when the arm changed or was not live; a renewal adds no event
#define GK_EV_DISARMED          12
#define GK_EV_TERMINATE         13
#define GK_EV_SUBMIT_FAILED     14  // arg = IOReturn of AsyncIO
#define GK_EV_USER_CLIENT       15  // arg = 1 started, 0 stopped
#define GK_EV_LEASE_EXPIRED     16  // a Start found the lease run out; arg = milliseconds past the deadline (capped at 0xFFFFFFFF)
#define GK_EV_FIRMWARE          17  // a Start declined for firmware; arg = the observed bcdDevice
#define GK_EV_DESCRIPTOR        18  // a Start declined for the descriptor; arg = the observed report descriptor length
#define GK_EV_READS_CUT         19  // a read ended because the link or the power went away (not resubmitted); arg = IOReturn (the first few only)
#define GK_EV_READS_RESTARTED   20  // reads submitted again; arg = (reason << 8) | reads submitted. reason: GK_RESTART_*
#define GK_EV_KICK              21  // arg = slot mask asked for
#define GK_EV_FEED_REGISTERED   22  // arg = 0
#define GK_EV_FEED_ENDED        23  // arg = 0 (the feed's user client stopped; a replaced feed adds no event)

#define GK_RESTART_POWER        1
#define GK_RESTART_KICK         2

#define GK_EVENT_CAP            32
#define GK_ERR_SLOTS            4
#define GK_MAX_CONSECUTIVE_ERRORS   8      // errors in a row after which the interface stops resubmitting (there is no clear-stall to try)

// The push: GK_SEL_REGISTER_FEED's completion gets 8 little-endian 64-bit words per pushed report (GDHubKeysCore.c packs them).
//   w0: slot (bits 0-7) | report ID (8-15) | length (16-31, the whole report's length) | flags (32-47)
//   w1: the push sequence of that slot: +1 per pushed report, never reset while the process lives
//   w2: the USB arrival time (the completion's completionTimestamp, mach ticks)
//   w3: the process nonce (changes when the keys process restarts)
//   w4...w7: the first 32 bytes of the report, zero-padded (a longer report is cut at 32; the length is in w0)
#define GKC_PUSH_WORDS          8
#define GKC_PUSH_FLAG_FIRST     1u      // the first push after the interface was claimed (a Start). Never set again by a feed change: the snapshot covers a new connection

// One event of the ring. 16 bytes.
typedef struct {
    uint64_t ticks;       // mach_absolute_time
    uint16_t kind;        // GK_EV_*
    uint16_t iface;       // slot or 0xFFFF
    uint32_t arg;
} gk_event;

// Everything the keys driver knows about one interface slot. 512 bytes. Offsets are the contract (GK_IF_OFF_* below). Counters have one writer (the
// interface service's own queue) and are written with relaxed atomic stores; status reads them without a lock, so two fields may differ by one read.
typedef struct {
    uint32_t slot;               //   0
    uint32_t ifNumber;           //   4  bInterfaceNumber read from the descriptor, 0 until a Start has read it (neither slot is interface 0)
    uint32_t present;            //   8  1 while a claimed service is started
    uint32_t pid;                //  12  getpid() at the last Start
    uint32_t starts;             //  16  claimed Starts
    uint32_t declines;           //  20  declined Starts
    uint32_t stops;              //  24
    uint32_t lastDecline;        //  28  GK_DECLINE_*
    uint64_t lastStartTicks;     //  32
    uint64_t lastStopTicks;      //  40
    int32_t  openStatus;         //  48  IOReturn of Open
    int32_t  copyPipeStatus;     //  52
    int32_t  firstSubmitStatus;  //  56  IOReturn of the first AsyncIO
    int32_t  lastSubmitStatus;   //  60
    uint32_t cfgTotalLength;     //  64  wTotalLength of the configuration descriptor (host's cached copy, no bus traffic)
    uint32_t cfgValue;           //  68  bConfigurationValue
    uint32_t ifClass;            //  72
    uint32_t ifSubClass;         //  76
    uint32_t ifProtocol;         //  80
    uint32_t numEndpoints;       //  84
    uint32_t altSetting;         //  88
    uint32_t epAddress;          //  92  the interrupt IN endpoint read from (0 = none found)
    uint32_t epAttributes;       //  96
    uint32_t epMaxPacket;        // 100  wMaxPacketSize (low 11 bits)
    uint32_t epInterval;         // 104  bInterval
    uint32_t buffers;            // 108  AsyncIO buffers in rotation
    uint32_t bufferBytes;        // 112
    uint32_t inEndpoints;        // 116  endpoint descriptors with direction IN (descriptor only)
    uint32_t outEndpoints;       // 120  endpoint descriptors with direction OUT (descriptor only: no OUT pipe is ever opened)
    uint32_t outstanding;        // 124  reads in flight now
    uint64_t packets;            // 128
    uint64_t bytes;              // 136
    uint64_t errors;             // 144  completions with a status other than success (not counting a read the driver's own Stop ended)
    uint64_t cutReads;           // 152  of those, reads cut by the link or the power going away (not resubmitted)
    uint64_t endOfLinkReads;     // 160  cut reads that a Stop followed (the normal end of a link: a switch-off)
    uint64_t retriedErrors;      // 168  errors that were resubmitted
    uint64_t pushes;             // 176  reports handed to the feed (AsyncCompletion calls)
    uint64_t dedupeSkips;        // 184  reports the touch dedupe left out
    uint64_t pushSeq;            // 192  the slot's push sequence (reports that mattered, fed or not)
    uint64_t firstPacketTicks;   // 200  completionTimestamp of the first packet
    uint64_t lastPacketTicks;    // 208
    uint64_t reportCount[GK_REPORT_IDS];   // 216..279  packets per byte 0 (0...6 each, 7 = 7 and above)
    uint32_t bcdDevice;          // 280  the receiver's bcdDevice from the host's cached device descriptor (0 = not read)
    uint32_t reportDescLen;      // 284  interface 1's HID report descriptor length from the cached configuration descriptor (0 = not found / not interface 1)
    uint32_t consecErrMax;       // 288  longest run of errors in a row
    uint32_t stalled;            // 292  1 = reads stopped after too many errors in a row (completions or failed submits); a good read, or a kick, clears it
    uint32_t restarts;           // 296  times reads were submitted again (power-on or kick)
    uint32_t kicks;              // 300
    int32_t  errCode[GK_ERR_SLOTS];     // 304  the first distinct IOReturn codes (cut reads included)
    uint32_t errCount[GK_ERR_SLOTS];    // 320
    uint32_t errOther;           // 336  errors whose code did not fit the table
    uint32_t inflightMask;       // 340  one bit per read buffer that is in flight
    uint32_t readsIdle;          // 344  1 = the interface is claimed, powered and not stopping, and NO read is in flight (the last one was cut or could not be
                                 //      submitted): nothing will complete by itself, the engine kicks. Cleared by the next successful submit, Start and Stop
    uint32_t reserved[41];       // 348..511
} gk_iface_wire;

// Offsets, for the Swift mirror and its test (the dext asserts them against the struct).
#define GK_IF_OFF_SLOT              0
#define GK_IF_OFF_IF_NUMBER         4
#define GK_IF_OFF_PRESENT           8
#define GK_IF_OFF_PID               12
#define GK_IF_OFF_STARTS            16
#define GK_IF_OFF_DECLINES          20
#define GK_IF_OFF_STOPS             24
#define GK_IF_OFF_LAST_DECLINE      28
#define GK_IF_OFF_LAST_START_TICKS  32
#define GK_IF_OFF_LAST_STOP_TICKS   40
#define GK_IF_OFF_OPEN_STATUS       48
#define GK_IF_OFF_COPY_PIPE_STATUS  52
#define GK_IF_OFF_FIRST_SUBMIT      56
#define GK_IF_OFF_LAST_SUBMIT       60
#define GK_IF_OFF_CFG_TOTAL_LEN     64
#define GK_IF_OFF_CFG_VALUE         68
#define GK_IF_OFF_IF_CLASS          72
#define GK_IF_OFF_IF_SUBCLASS       76
#define GK_IF_OFF_IF_PROTOCOL       80
#define GK_IF_OFF_NUM_ENDPOINTS     84
#define GK_IF_OFF_ALT_SETTING       88
#define GK_IF_OFF_EP_ADDRESS        92
#define GK_IF_OFF_EP_ATTRIBUTES     96
#define GK_IF_OFF_EP_MAX_PACKET     100
#define GK_IF_OFF_EP_INTERVAL       104
#define GK_IF_OFF_BUFFERS           108
#define GK_IF_OFF_BUFFER_BYTES      112
#define GK_IF_OFF_IN_ENDPOINTS      116
#define GK_IF_OFF_OUT_ENDPOINTS     120
#define GK_IF_OFF_OUTSTANDING       124
#define GK_IF_OFF_PACKETS           128
#define GK_IF_OFF_BYTES             136
#define GK_IF_OFF_ERRORS            144
#define GK_IF_OFF_CUT_READS         152
#define GK_IF_OFF_END_OF_LINK       160
#define GK_IF_OFF_RETRIED           168
#define GK_IF_OFF_PUSHES            176
#define GK_IF_OFF_DEDUPE_SKIPS      184
#define GK_IF_OFF_PUSH_SEQ          192
#define GK_IF_OFF_FIRST_PACKET      200
#define GK_IF_OFF_LAST_PACKET       208
#define GK_IF_OFF_REPORT_COUNT      216
#define GK_IF_OFF_BCD_DEVICE        280
#define GK_IF_OFF_REPORT_DESC_LEN   284
#define GK_IF_OFF_CONSEC_ERR_MAX    288
#define GK_IF_OFF_STALLED           292
#define GK_IF_OFF_RESTARTS          296
#define GK_IF_OFF_KICKS             300
#define GK_IF_OFF_ERR_CODE          304
#define GK_IF_OFF_ERR_COUNT         320
#define GK_IF_OFF_ERR_OTHER         336
#define GK_IF_OFF_INFLIGHT_MASK     340
#define GK_IF_OFF_READS_IDLE        344
#define GK_IF_SIZE                  512

// The status structure (selector 3): a 128-byte header, the events, then one gk_iface_wire per slot.
#define GK_STATUS_VERSION           2
#define GK_ST_OFF_VERSION           0     // u16
#define GK_ST_OFF_SIZE              2     // u16 (bytes written; the whole structure is always written)
#define GK_ST_OFF_BUILD             4     // u32 driver build (CURRENT_PROJECT_VERSION)
#define GK_ST_OFF_NONCE             8     // u64 mach_absolute_time at the root's Start (an identity of this process)
#define GK_ST_OFF_PID               16    // u32
#define GK_ST_OFF_ARM_MASK          20    // u32 the arm's interface mask (0 = not armed)
#define GK_ST_OFF_FLAGS             24    // u32 GK_FLAG_*
#define GK_ST_OFF_ARM_BUFFERS       28    // u32
#define GK_ST_OFF_ROOT_STARTS       32    // u32 roots started in this process
#define GK_ST_OFF_ROOT_STOPS        36    // u32
#define GK_ST_OFF_NOW_TICKS         40    // u64 mach_absolute_time when the status was made
#define GK_ST_OFF_TB_NUMER          48    // u32 mach timebase: ns = ticks * numer / denom
#define GK_ST_OFF_TB_DENOM          52    // u32
#define GK_ST_OFF_ARM_LEASE_MS      56    // u32 the lease the last arm asked for
#define GK_ST_OFF_ARM_BCD           60    // u32 the armed bcdDevice (0 = not checked)
#define GK_ST_OFF_UPTIME_NS         64    // u64 uptime (mach ticks as nanoseconds) when the status was made: the clock of the deadline below
#define GK_ST_OFF_EVENT_COUNT       72    // u32 events recorded in all (the ring keeps the last GK_EVENT_CAP)
#define GK_ST_OFF_EVENT_CAP         76    // u32
#define GK_ST_OFF_IFACE_COUNT       80    // u32
#define GK_ST_OFF_IFACE_STRIDE      84    // u32
#define GK_ST_OFF_EVENT_OFFSET      88    // u32
#define GK_ST_OFF_IFACE_OFFSET      92    // u32
#define GK_ST_OFF_ARM_DEADLINE_NS   96    // u64 the lease's deadline on the uptime clock (0 = not armed); lease left = deadline - uptime
#define GK_ST_OFF_ARM_DESC_LEN      104   // u32 the armed interface-1 report descriptor length (0 = not checked)
#define GK_ST_OFF_FEED              108   // u32 1 while a feed (selector 5) is registered
#define GK_ST_OFF_ARM_NS            112   // u64 uptime when the driver was last armed (0 = never in this process)
#define GK_ST_HEADER_SIZE           128
#define GK_ST_EVENT_BYTES           16
#define GK_STATUS_SIZE              (GK_ST_HEADER_SIZE + GK_EVENT_CAP * GK_ST_EVENT_BYTES + GK_SLOT_COUNT * GK_IF_SIZE)   /* 1664 */
#define GK_FLAG_ARMED               1u    // an arm is live: mask not 0 and the lease has not run out
#define GK_FLAG_DECLINE_BUILD       2u
#define GK_FLAG_TERMINATING         4u
#define GK_FLAG_POWERED             8u

// The snapshot structure (selector 7): a header, then per slot a slot header and one 64-byte entry per report ID 0...7: the last report pushed with that ID.
// An entry is 8 words: w0 = valid (bit 0-7) | report ID (8-15) | length (16-31); w1 = the push sequence it was pushed with; w2 = USB arrival time (ticks);
// w3 = 0; w4...w7 = the first 32 bytes of the report. A report skipped by the dedupe never enters it.
#define GK_SNAP_VERSION             1
#define GK_SNAP_OFF_VERSION         0     // u16
#define GK_SNAP_OFF_SIZE            2     // u16
#define GK_SNAP_OFF_SLOT_COUNT      4     // u32
#define GK_SNAP_OFF_SLOT_STRIDE     8     // u32
#define GK_SNAP_OFF_ENTRY_COUNT     12    // u32 entries per slot (GK_REPORT_IDS)
#define GK_SNAP_OFF_ENTRY_SIZE      16    // u32
#define GK_SNAP_OFF_TORN            20    // u32 entries that never settled while the snapshot was read (they are left empty)
#define GK_SNAP_OFF_NONCE           24    // u64
#define GK_SNAP_HEADER_SIZE         32
#define GK_SNAP_SLOT_OFF_SEQ        0     // u64 the slot's current push sequence
#define GK_SNAP_SLOT_HEADER         16
#define GK_SNAP_ENTRY_SIZE          64
#define GK_SNAP_ENTRY_OFF_VALID     0     // u8
#define GK_SNAP_ENTRY_OFF_ID        1     // u8
#define GK_SNAP_ENTRY_OFF_LEN       2     // u16
#define GK_SNAP_ENTRY_OFF_SEQ       8     // u64
#define GK_SNAP_ENTRY_OFF_ARRIVAL   16    // u64
#define GK_SNAP_ENTRY_OFF_DATA      32
#define GK_SNAP_SLOT_SIZE           (GK_SNAP_SLOT_HEADER + GK_REPORT_IDS * GK_SNAP_ENTRY_SIZE)   /* 528 */
#define GK_SNAP_SIZE                (GK_SNAP_HEADER_SIZE + GK_SLOT_COUNT * GK_SNAP_SLOT_SIZE)   /* 1088 */

#endif
