// Slots 1 and 2: the virtual keyboard and mouse (D8, docs/plans/driver-keyboard-mouse-plan.md). An IOUserHIDDevice created by the
// ROOT with Create(root, "GDHubKeyboardProperties" | "GDHubPointerProperties", ...). One class serves both: its identity, descriptor
// and neutral reports come from the spec blob the app sent with createDevice, staged in the registry for its slot by the user client.
//
// What it is not: the pad. No source word, no tap token, no hold, no meter. A report that reaches postInput is handed to the HID stack.
// Who may post is decided before that, by the user client (only the owner's client creates and posts to these slots).
//
// Nothing stays pressed: it sends its all-up (neutral) reports before it stops (Stop) and before the Mac sleeps (SetPowerState), and
// the user client's watchdog and the engine send them at the other times (silence, release, destroy).
//
// Queue: every method of this class runs on the device's default queue (rank 5). postInput and postInputNeutral, Stop and
// SetPowerState are the only callers of handleReport. It calls no GDHub object: it reads the registry (a private lock, no callouts)
// and calls the kernel (handleReport, CompleteReport). It is kept as small as the pad's stub path: a crash here takes the pad
// and the receiver tap with it (one driver process).
#include "GDHubInternal.h"
#include "GDHubVirtualHID.h"
#include "GDHubVirtualInput.h"

struct GDHubVirtualInput_IVars {
    OSData * spec;                                          // +1; read in handleStart, immutable afterwards
    IODispatchQueue * queue;                                // retained copy of this device's default queue
    IOBufferMemoryDescriptor * neutral[GDHUB_MAX_INPUT_REPORTS];   // prefilled, fixed length (SetLength once)
    uint32_t neutralLen[GDHUB_MAX_INPUT_REPORTS];
    uint32_t neutralCount;
    uint32_t slot;                                          // GDHUB_SLOT_KEYBOARD or GDHUB_SLOT_POINTER, for the log
    bool stopping;                                          // written in Stop, read in the posting methods: atomic
    bool loggedOutput;
};

bool GDHubVirtualInput::init()
{
    if (!super::init()) return false;
    ivars = IONewZero(GDHubVirtualInput_IVars, 1);
    return ivars != nullptr;
}

void GDHubVirtualInput::free()
{
    if (ivars) {
        OSSafeReleaseNULL(ivars->spec);
        OSSafeReleaseNULL(ivars->queue);
        for (uint32_t i = 0; i < GDHUB_MAX_INPUT_REPORTS; i++) OSSafeReleaseNULL(ivars->neutral[i]);
    }
    IOSafeDeleteNULL(ivars, GDHubVirtualInput_IVars, 1);
    super::free();
}

IODispatchQueue * GDHubInputQueue(GDHubVirtualInput * dev)
{
    return (dev && dev->ivars) ? dev->ivars->queue : nullptr;
}

// Builds the prefilled neutral buffers: one per input-table entry, length set once, bytes copied once.
static bool buildNeutrals(GDHubVirtualInput_IVars * iv)
{
    iv->neutralCount = GDHubSpecInputCount(iv->spec);
    if (iv->neutralCount < 1 || iv->neutralCount > GDHUB_MAX_INPUT_REPORTS) return false;
    for (uint32_t i = 0; i < iv->neutralCount; i++) {
        uint32_t len = 0;
        const uint8_t * bytes = GDHubSpecNeutral(iv->spec, i, &len);
        if (!bytes || len == 0 || len > GDHUB_MAX_REPORT) return false;
        IOBufferMemoryDescriptor * b = nullptr;
        if (IOBufferMemoryDescriptor::Create(kIOMemoryDirectionInOut, len, 0, &b) != kIOReturnSuccess || !b) return false;
        iv->neutral[i] = b;
        IOAddressSegment range = {};
        if (b->SetLength(len) != kIOReturnSuccess || b->GetAddressRange(&range) != kIOReturnSuccess ||
            !range.address || range.length < len) return false;
        memcpy((void *)range.address, bytes, len);
        iv->neutralLen[i] = len;
    }
    return true;
}

// Posts every neutral report, once each. No allocation (the buffers were built in handleStart). Returns the last error, or success.
static kern_return_t sendNeutral(GDHubVirtualInput * self, GDHubVirtualInput_IVars * iv)
{
    kern_return_t result = kIOReturnSuccess;
    uint64_t now = mach_absolute_time();
    for (uint32_t i = 0; i < iv->neutralCount; i++) {
        kern_return_t kr = self->handleReport(now, iv->neutral[i], iv->neutralLen[i], kIOHIDReportTypeInput, 0);
        if (kr != kIOReturnSuccess) result = kr;
    }
    return result;
}

bool GDHubVirtualInput::handleStart(IOService * provider)
{
    // Only a device that the root is creating right now may start (a registry slot in CREATING); anything else is refused.
    if (!OSDynamicCast(GDHubVirtualHID, provider)) { GDLog("input start: provider is not the root"); return false; }
    // Which device am I? The slot is in my own personality table (GDHubSlot: 1 keyboard, 2 mouse, project.yml), read from my own registry
    // properties. Nothing else says: the two tables are otherwise the same, and both devices may be starting at once. No valid slot, no start.
    OSDictionary * props = nullptr;
    if (CopyProperties(&props) == kIOReturnSuccess && props) ivars->slot = (uint32_t)OSDictionaryGetUInt64Value(props, "GDHubSlot");
    OSSafeReleaseNULL(props);
    if (ivars->slot != GDHUB_SLOT_KEYBOARD && ivars->slot != GDHUB_SLOT_POINTER) {
        GDLog("input start: no valid GDHubSlot in my properties (%u)", (unsigned)ivars->slot);
        ivars->slot = 0;
        return false;
    }
    ivars->spec = GDHubCopyInputSpec(ivars->slot);                   // THIS slot's spec, and only while this slot is CREATING or LIVE
    if (!ivars->spec) { GDLog("input start: no spec staged for slot %u", (unsigned)ivars->slot); return false; }
    if (CopyDispatchQueue(kIOServiceDefaultQueueName, &ivars->queue) != kIOReturnSuccess) ivars->queue = nullptr;   // GDH_SYNC just skips
    if (!buildNeutrals(ivars)) { GDLog("input start: neutral buffers could not be built (slot %u)", (unsigned)ivars->slot); return false; }
    GDLog("input start: slot %u %04x:%04x", (unsigned)ivars->slot, (unsigned)GDHubSpecU32(ivars->spec, GDHUB_SPEC_OFF_VENDOR),
          (unsigned)GDHubSpecU32(ivars->spec, GDHUB_SPEC_OFF_PRODUCT));
    if (!super::handleStart(provider)) return false;   // super calls newDeviceDescription / newReportDescriptor
    // Register last: from here on the user client can find and use this device. If the registry refuses (the slot is not CREATING
    // any more), the start fails and the root cleans up.
    if (gdhr_input_started(GDHubReg(), ivars->slot, static_cast<OSObject *>(this)) != GDHR_OK) {
        GDLog("input start: registry refused (slot %u not in CREATING)", (unsigned)ivars->slot);
        return false;
    }
    // Deliberately no JoinPMTree(): the pad does not join either, and a device made with Create() is not on the power tree unless it
    // does. So SetPowerState below may never run for it; the engine's own release before sleep is the first line, this and Stop the
    // second. D8c measures it (hold a key, sleep, wake); joining the tree is the one-line fix if the key is ever left down.
    return true;
}

kern_return_t IMPL(GDHubVirtualInput, Stop)
{
    GDLog("input stop: slot %u", (unsigned)ivars->slot);
    // The all-up report goes out first: after this nothing is posted (every later submission returns NotReady), and a key that was
    // down when the device is taken away is up as far as macOS is concerned.
    if (!__atomic_load_n(&ivars->stopping, __ATOMIC_RELAXED) && ivars->neutralCount != 0) (void)sendNeutral(this, ivars);
    __atomic_store_n(&ivars->stopping, true, __ATOMIC_RELAXED);
    gdhr_input_stopped(GDHubReg(), static_cast<OSObject *>(this));   // no-op if DestroyInput already took it
    return Stop(provider, SUPERDISPATCH);
}

// Make the device safe, then pass the call to super (IOService.iig:250-262). Off: the Mac is going to sleep, so all keys and buttons up.
kern_return_t IMPL(GDHubVirtualInput, SetPowerState)
{
    if (powerFlags == kIOServicePowerCapabilityOff && !__atomic_load_n(&ivars->stopping, __ATOMIC_RELAXED) && ivars->neutralCount != 0) {
        (void)sendNeutral(this, ivars);
        GDLog("input power off: slot %u all up", (unsigned)ivars->slot);
    }
    return SetPowerState(powerFlags, SUPERDISPATCH);
}

OSDictionary * GDHubVirtualInput::newDeviceDescription(void)
{
    return GDHubSpecCreateDescription(ivars->spec);
}

OSData * GDHubVirtualInput::newReportDescriptor(void)
{
    return GDHubSpecCreateDescriptor(ivars->spec);
}

// One input report (a complete report with its ID, exactly one of the spec's input-table entries: the user client checked that).
// Runs on this device's queue (iig RPC from the user client).
kern_return_t IMPL(GDHubVirtualInput, postInput)
{
    if (__atomic_load_n(&ivars->stopping, __ATOMIC_RELAXED)) return kIOReturnNotReady;
    if (!report || length == 0 || length > GDHUB_MAX_REPORT) return kIOReturnBadArgument;
    return handleReport(mach_absolute_time(), report, length, kIOHIDReportTypeInput, 0);
}

// Every neutral report of the spec (watchdog, postNeutral selector, destroy, root Stop). Never held back by anything.
kern_return_t IMPL(GDHubVirtualInput, postInputNeutral)
{
    (void)reason;
    if (__atomic_load_n(&ivars->stopping, __ATOMIC_RELAXED)) return kIOReturnNotReady;
    return sendNeutral(this, ivars);
}

// The keyboard's LED report (output 0x01: Num Lock, Caps Lock, ...) arrives here when macOS lights an LED. Nothing on a virtual keyboard
// has an LED, so it is accepted and completed at once, never forwarded. The first one is logged (type and report ID), to see what
// macOS sends.
kern_return_t GDHubVirtualInput::setReport(IOMemoryDescriptor * report, IOHIDReportType reportType, IOOptionBits options,
                                           uint32_t completionTimeout, OSAction * action)
{
    (void)report; (void)completionTimeout;
    if (!ivars->loggedOutput) {
        ivars->loggedOutput = true;
        GDLog("input setReport: slot %u type %u id 0x%02x (accepted, ignored)", (unsigned)ivars->slot, (unsigned)reportType,
              (unsigned)(options & 0xFF));
    }
    if (action) CompleteReport(action, kIOReturnSuccess, 0);
    return kIOReturnSuccess;
}

// A read of a report from the device (a feature or an LED state): nothing is kept, so it is answered as unsupported, as the pad's is.
kern_return_t GDHubVirtualInput::getReport(IOMemoryDescriptor * report, IOHIDReportType reportType, IOOptionBits options,
                                           uint32_t completionTimeout, OSAction * action)
{
    (void)report; (void)reportType; (void)options; (void)completionTimeout;
    if (action) CompleteReport(action, kIOReturnUnsupported, 0);
    return kIOReturnUnsupported;
}
