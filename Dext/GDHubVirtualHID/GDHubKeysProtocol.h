#ifndef GDHubKeysProtocol_h
#define GDHubKeysProtocol_h
// Wire contract GDHub <-> the keys root of GDHub's own driver (K1b of docs/plans/omega-keys-driver-plan.md: the first slice of K2's driver part).
// The keys root runs in a second driver process of com.interlinked.gdhub.VirtualHID (server name `<bundle id>.keys`), apart from the virtual pad.
// Little-endian, fixed offsets; the Swift mirror is Sources/GDHub/Output/VirtualHID/KeysProbeProtocol.swift and KeysProbeProtocolTests pins the two to
// each other. Plain C so both sides can read it. There is no crash selector, here or anywhere in Dext/ (the owner allowed a crash of the throwaway probe
// only, which no longer exists).
#include <stdint.h>

#define GK_PROTOCOL_VERSION     1
#define GK_USERCLIENT_TYPE      0

// Selectors. The Team ID check runs inside `hello`; every other selector needs a passed hello.
#define GK_SEL_HELLO            0   // scalars in: protocol version. out: protocol, build, pid, nonce
#define GK_SEL_ARM              1   // scalars in: buffer count (1...4). out: armed (1). The next Start of an interface personality claims
#define GK_SEL_DISARM           2   // no arguments. The next Start declines. Nothing that is already claimed is let go
#define GK_SEL_STATUS           3   // structure out: GK_STATUS_SIZE bytes (layout below)
#define GK_SEL_TERMINATE        4   // no arguments; only in a build with GDHUB_DEV_TERMINATE (as the main driver's devTerminate). Interface services, then the root, end
#define GK_SEL_COUNT            5

#define GK_MAX_BUFFERS          4

// Interface slots: the personality that matched. Slot 0 = interface 1 (keys, touch, consumer), slot 1 = interface 5 (Xbox protocol).
#define GK_SLOT_IF1             0
#define GK_SLOT_IF5             1
#define GK_SLOT_COUNT           2

// Why a Start declined (gk_iface_wire.lastDecline).
#define GK_DECLINE_NONE         0
#define GK_DECLINE_BUILD        1   // a GDHUB_KEYS_DECLINE=1 build declines always
#define GK_DECLINE_NOT_ARMED    2
#define GK_DECLINE_TERMINATING  3
#define GK_DECLINE_PROVIDER     4   // the provider is not an IOUSBHostInterface
#define GK_DECLINE_SETUP        5   // descriptor, pipe, buffers or action could not be made
#define GK_DECLINE_NO_ENDPOINT  6   // no interrupt IN endpoint in the interface descriptor
#define GK_DECLINE_OPEN         7   // Open of the interface failed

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
#define GK_EV_STALLED           10  // resubmission stopped after too many errors in a row
#define GK_EV_ARMED             11  // arg = buffer count
#define GK_EV_DISARMED          12
#define GK_EV_TERMINATE         13
#define GK_EV_SUBMIT_FAILED     14  // arg = IOReturn of AsyncIO
#define GK_EV_USER_CLIENT       15  // arg = 1 started, 0 stopped

#define GK_EVENT_CAP            32
#define GK_REPORT_BUCKETS       8   // byte 0 of a packet: 0...6 each, 7 = 7 and above
#define GK_HIST_BINS            16  // inter-arrival time in microseconds, bin = floor(log2(us)) clamped to 0...15 (0 us -> 0)
#define GK_ERR_SLOTS            4
#define GK_LAST_BYTES           32

// One event of the ring. 16 bytes.
typedef struct {
    uint64_t ticks;       // mach_absolute_time
    uint16_t kind;        // GK_EV_*
    uint16_t iface;       // slot or 0xFFFF
    uint32_t arg;
} gk_event;

// What one byte-0 value (report ID on interface 1, message type on interface 5) delivered. 56 bytes.
typedef struct {
    uint64_t count;
    uint32_t lastLen;
    uint32_t minLen;
    uint32_t maxLen;
    uint32_t lastFirstByte;   // the exact byte 0 of the last packet (bucket 7 holds every value from 7 up)
    uint8_t  last[GK_LAST_BYTES];   // the first 32 bytes of the last packet
} gk_report;

// Everything the keys driver knows about one interface slot. 1024 bytes. Offsets are the contract (GK_IF_OFF_* below).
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
    uint32_t outstanding;        // 124  AsyncIO requests in flight now
    uint64_t packets;            // 128
    uint64_t bytes;              // 136
    uint64_t errors;             // 144  completions with a status other than success (aborts included)
    uint64_t aborted;            // 152  of those, kIOReturnAborted
    uint64_t firstPacketTicks;   // 160  completionTimestamp of the first packet
    uint64_t lastPacketTicks;    // 168
    uint64_t deltaCount;         // 176  inter-arrival times measured (packets - 1 while reads are continuous)
    uint64_t deltaMinTicks;      // 184
    uint64_t deltaMaxTicks;      // 192
    uint64_t deltaSumTicks;      // 200
    uint32_t deltaHist[GK_HIST_BINS];   // 208..271
    int32_t  errCode[GK_ERR_SLOTS];     // 272  the first distinct IOReturn codes
    uint32_t errCount[GK_ERR_SLOTS];    // 288
    uint32_t errOther;           // 304  errors whose code did not fit the table
    uint32_t consecErrMax;       // 308  longest run of errors in a row
    uint32_t stalled;            // 312  1 = resubmission stopped
    uint32_t pad0;               // 316
    gk_report reports[GK_REPORT_BUCKETS];   // 320..767
    uint32_t reserved[64];       // 768..1023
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
#define GK_IF_OFF_ABORTED           152
#define GK_IF_OFF_FIRST_PACKET      160
#define GK_IF_OFF_LAST_PACKET       168
#define GK_IF_OFF_DELTA_COUNT       176
#define GK_IF_OFF_DELTA_MIN         184
#define GK_IF_OFF_DELTA_MAX         192
#define GK_IF_OFF_DELTA_SUM         200
#define GK_IF_OFF_DELTA_HIST        208
#define GK_IF_OFF_ERR_CODE          272
#define GK_IF_OFF_ERR_COUNT         288
#define GK_IF_OFF_ERR_OTHER         304
#define GK_IF_OFF_CONSEC_ERR_MAX    308
#define GK_IF_OFF_STALLED           312
#define GK_IF_OFF_REPORTS           320
#define GK_REPORT_SIZE              56
#define GK_REPORT_OFF_COUNT         0
#define GK_REPORT_OFF_LAST_LEN      8
#define GK_REPORT_OFF_MIN_LEN       12
#define GK_REPORT_OFF_MAX_LEN       16
#define GK_REPORT_OFF_FIRST_BYTE    20
#define GK_REPORT_OFF_LAST          24
#define GK_IF_SIZE                  1024

// The status structure (selector 3): a 128-byte header, the events, then one gk_iface_wire per slot.
#define GK_STATUS_VERSION           1
#define GK_ST_OFF_VERSION           0     // u16
#define GK_ST_OFF_SIZE              2     // u16 (bytes written; the whole structure is always written)
#define GK_ST_OFF_BUILD             4     // u32 driver build (CURRENT_PROJECT_VERSION)
#define GK_ST_OFF_NONCE             8     // u64 mach_absolute_time at the root's Start (an identity of this process)
#define GK_ST_OFF_PID               16    // u32
#define GK_ST_OFF_RESERVED20        20    // u32, 0 (was the role of the second root of the K1 probe)
#define GK_ST_OFF_FLAGS             24    // u32 GK_FLAG_*
#define GK_ST_OFF_ARM_BUFFERS       28    // u32
#define GK_ST_OFF_ROOT_STARTS       32    // u32 roots started in this process
#define GK_ST_OFF_ROOT_STOPS        36    // u32
#define GK_ST_OFF_NOW_TICKS         40    // u64 mach_absolute_time when the status was made
#define GK_ST_OFF_TB_NUMER          48    // u32 mach timebase: ns = ticks * numer / denom
#define GK_ST_OFF_TB_DENOM          52    // u32
#define GK_ST_OFF_CPU_NS            56    // u64 CPU time of this process (user + system)
#define GK_ST_OFF_UPTIME_NS         64    // u64 CLOCK_UPTIME_RAW when the status was made
#define GK_ST_OFF_EVENT_COUNT       72    // u32 events recorded in all (the ring keeps the last GK_EVENT_CAP)
#define GK_ST_OFF_EVENT_CAP         76    // u32
#define GK_ST_OFF_IFACE_COUNT       80    // u32
#define GK_ST_OFF_IFACE_STRIDE      84    // u32
#define GK_ST_OFF_EVENT_OFFSET      88    // u32
#define GK_ST_OFF_IFACE_OFFSET      92    // u32
#define GK_ST_OFF_ARM_NS            96    // u64 uptime when the driver was last armed (0 = never in this process)
#define GK_ST_HEADER_SIZE           128
#define GK_ST_EVENT_BYTES           16
#define GK_STATUS_SIZE              (GK_ST_HEADER_SIZE + GK_EVENT_CAP * GK_ST_EVENT_BYTES + GK_SLOT_COUNT * GK_IF_SIZE)   /* 2688 */
#define GK_FLAG_ARMED               1u
#define GK_FLAG_DECLINE_BUILD       2u
#define GK_FLAG_TERMINATING         4u
#define GK_FLAG_POWERED             8u

#endif
