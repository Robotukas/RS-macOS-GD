// The probe's USB interface service (throwaway). See GDHubKeysProbe.h for the rules: it only READS.
//
// Queue: Start, Stop, SetPowerState and every ReadComplete run on this service's default queue, which is serial, so the slot's counters
// have one writer (the status selector reads them under the slot's seqlock). The packet path (ReadComplete) allocates nothing, takes no
// lock and logs nothing: it updates counters, copies at most 32 bytes, and resubmits the same buffer.
#include "GDHubKeysProbe.h"
#include "GDHubKeysProbeInterface.h"

struct GDHubKeysProbeInterface_IVars {
    IOUSBHostInterface * itf;                       // +1, released in free()
    IOUSBHostPipe * pipe;                           // +1 from CopyPipe
    IOBufferMemoryDescriptor * buf[KP_MAX_BUFFERS];
    uint8_t * addr[KP_MAX_BUFFERS];
    OSAction * action[KP_MAX_BUFFERS];
    uint32_t nBuf, bufBytes;
    uint32_t slot;                                  // KP_SLOT_*; 0xFFFF until the descriptor has been read
    uint32_t consec, errEvents;
    uint64_t tbNumer, tbDenom;
    bool opened, claimed, stopping, superStopped;   // `stopping` is atomic
};

bool GDHubKeysProbeInterface::init()
{
    if (!super::init()) return false;
    ivars = IONewZero(GDHubKeysProbeInterface_IVars, 1);
    if (!ivars) return false;
    ivars->slot = 0xFFFF;
    mach_timebase_info_data_t tb = {0, 0};
    mach_timebase_info(&tb);
    ivars->tbNumer = tb.numer ? tb.numer : 1;
    ivars->tbDenom = tb.denom ? tb.denom : 1;
    return true;
}

// An OSAction retains its target until it is cancelled (OSAction.iig), so Stop cancels the actions; free() then runs.
void GDHubKeysProbeInterface::free()
{
    if (ivars) {
        for (uint32_t i = 0; i < KP_MAX_BUFFERS; i++) {
            OSSafeReleaseNULL(ivars->action[i]);
            OSSafeReleaseNULL(ivars->buf[i]);
        }
        OSSafeReleaseNULL(ivars->pipe);
        OSSafeReleaseNULL(ivars->itf);
    }
    IOSafeDeleteNULL(ivars, GDHubKeysProbeInterface_IVars, 1);
    super::free();
}

// ---------------------------------------------------------------------------------------------------------------
// Start

// A declined or failed Start undoes the super Start (the documented pattern; T0.2 measured that Apple's driver then attaches).
#define KP_FAIL_START(kr) do { teardown(this, ivars); ivars->superStopped = true; Stop(provider, SUPERDISPATCH); return (kr); } while (0)

static void teardown(GDHubKeysProbeInterface * self, GDHubKeysProbeInterface_IVars * iv)
{
    for (uint32_t i = 0; i < KP_MAX_BUFFERS; i++) {
        if (iv->action[i]) iv->action[i]->Cancel(^{});
        OSSafeReleaseNULL(iv->action[i]);
        OSSafeReleaseNULL(iv->buf[i]);
        iv->addr[i] = nullptr;
    }
    OSSafeReleaseNULL(iv->pipe);
    if (iv->opened && iv->itf) { iv->itf->Close(self, 0); iv->opened = false; }
}

static void declined(KPSlot * s, uint32_t slotIdx, uint32_t why, kern_return_t kr)
{
    if (s) {
        kp_slot_write_begin(s);
        s->w.declines++;
        s->w.lastDecline = why;
        kp_slot_write_end(s);
    }
    kp_event_add(KP_EV_IF_DECLINED, (uint16_t)slotIdx, why);
    KPLog("interface start declined: slot %u reason %u (0x%x)", (unsigned)slotIdx, (unsigned)why, (unsigned)kr);
}

static void submit(GDHubKeysProbeInterface_IVars * iv, kp_iface_wire * w, uint32_t idx)
{
    kern_return_t kr = iv->pipe->AsyncIO(iv->buf[idx], iv->bufBytes, iv->action[idx], 0);
    w->lastSubmitStatus = kr;
    if (kr == kIOReturnSuccess) {
        w->outstanding++;
    } else {
        kp_event_add(KP_EV_SUBMIT_FAILED, (uint16_t)iv->slot, (uint32_t)kr);
    }
}

kern_return_t IMPL(GDHubKeysProbeInterface, Start)
{
    kern_return_t kr = Start(provider, SUPERDISPATCH);
    if (kr != kIOReturnSuccess) { KPLog("interface start: super Start failed 0x%x", (unsigned)kr); return kr; }
    ivars->itf = OSDynamicCast(IOUSBHostInterface, provider);
    if (!ivars->itf) { declined(nullptr, 0xFFFF, KP_DECLINE_PROVIDER, kIOReturnBadArgument); KP_FAIL_START(kIOReturnBadArgument); }
    ivars->itf->retain();

    // The configuration descriptor is the host's cached copy (no bus traffic). Read it for every Start, declined or not: it is the
    // K0 gap (endpoint address, bInterval, wMaxPacketSize) and reading it claims nothing.
    const IOUSBConfigurationDescriptor * cfg = ivars->itf->CopyConfigurationDescriptor();
    const IOUSBInterfaceDescriptor * ifd = cfg ? ivars->itf->GetInterfaceDescriptor(cfg) : nullptr;
    if (!cfg || !ifd) {
        if (cfg) IOUSBHostFreeDescriptor(cfg);
        declined(nullptr, 0xFFFF, KP_DECLINE_SETUP, kIOReturnNotFound);
        KP_FAIL_START(kIOReturnNotFound);
    }
    uint32_t ifNumber = ifd->bInterfaceNumber;
    uint32_t slot = ifNumber == 1 ? KP_SLOT_IF1 : (ifNumber == 5 ? KP_SLOT_IF5 : 0xFFFF);
    if (slot == 0xFFFF) {
        IOUSBHostFreeDescriptor(cfg);
        declined(nullptr, 0xFFFF, KP_DECLINE_PROVIDER, kIOReturnBadArgument);
        KP_FAIL_START(kIOReturnBadArgument);
    }
    ivars->slot = slot;
    KPSlot * s = &gKP.slot[slot];
    kp_iface_wire * w = &s->w;

    uint32_t inCount = 0, outCount = 0, epAddr = 0, epAttr = 0, epMax = 0, epInt = 0;
    const IOUSBEndpointDescriptor * ep = nullptr;
    while ((ep = IOUSBGetNextEndpointDescriptor(cfg, ifd, (const IOUSBDescriptorHeader *)ep)) != nullptr) {
        if (ep->bEndpointAddress & kIOUSBEndpointDescriptorDirection) {
            inCount++;
            if (epAddr == 0 && (ep->bmAttributes & kIOUSBEndpointDescriptorTransferType) == kIOUSBEndpointDescriptorTransferTypeInterrupt) {
                epAddr = ep->bEndpointAddress;
                epAttr = ep->bmAttributes;
                epMax = ep->wMaxPacketSize & 0x7FF;
                epInt = ep->bInterval;
            }
        } else {
            outCount++;                         // counted from the descriptor only: no OUT pipe is ever opened
        }
    }
    kp_slot_write_begin(s);
    w->ifNumber = ifNumber;
    w->pid = (uint32_t)getpid();
    w->cfgTotalLength = cfg->wTotalLength;
    w->cfgValue = cfg->bConfigurationValue;
    w->ifClass = ifd->bInterfaceClass;
    w->ifSubClass = ifd->bInterfaceSubClass;
    w->ifProtocol = ifd->bInterfaceProtocol;
    w->numEndpoints = ifd->bNumEndpoints;
    w->altSetting = ifd->bAlternateSetting;
    w->epAddress = epAddr;
    w->epAttributes = epAttr;
    w->epMaxPacket = epMax;
    w->epInterval = epInt;
    w->inEndpoints = inCount;
    w->outEndpoints = outCount;
    kp_slot_write_end(s);
    IOUSBHostFreeDescriptor(cfg);

    // The gate: claim only while armed (and not terminating, and not a decline build). Declined before anything is opened.
    uint32_t why = kp_gate();
    if (why != KP_DECLINE_NONE) { declined(s, slot, why, kIOReturnUnsupported); KP_FAIL_START(kIOReturnUnsupported); }
    if (epAddr == 0) { declined(s, slot, KP_DECLINE_NO_ENDPOINT, kIOReturnNotFound); KP_FAIL_START(kIOReturnNotFound); }

    // Open the interface (a session only: no alternate-setting option, so no SET_INTERFACE).
    kr = ivars->itf->Open(this, 0, nullptr);
    kp_slot_write_begin(s); w->openStatus = kr; kp_slot_write_end(s);
    if (kr != kIOReturnSuccess) {
        kp_event_add(KP_EV_OPEN_FAILED, (uint16_t)slot, (uint32_t)kr);
        declined(s, slot, KP_DECLINE_OPEN, kr);
        KP_FAIL_START(kr);
    }
    ivars->opened = true;

    // The one pipe: the interrupt IN endpoint found above. Never another address.
    kr = ivars->itf->CopyPipe((uint8_t)epAddr, &ivars->pipe);
    kp_slot_write_begin(s); w->copyPipeStatus = kr; kp_slot_write_end(s);
    if (kr != kIOReturnSuccess || !ivars->pipe) { declined(s, slot, KP_DECLINE_SETUP, kr); KP_FAIL_START(kr != kIOReturnSuccess ? kr : kIOReturnNoDevice); }

    uint32_t n = KP_ALOAD(gKP.armBuffers);
    if (n < 1) n = 1;
    if (n > KP_MAX_BUFFERS) n = KP_MAX_BUFFERS;
    uint32_t bytes = epMax < 8 ? 8 : (epMax > 1024 ? 1024 : epMax);
    for (uint32_t i = 0; i < n; i++) {
        IOAddressSegment seg = {};
        kr = ivars->itf->CreateIOBuffer(kIOMemoryDirectionIn, bytes, &ivars->buf[i]);
        if (kr == kIOReturnSuccess && ivars->buf[i]) kr = ivars->buf[i]->SetLength(bytes);
        if (kr == kIOReturnSuccess) kr = ivars->buf[i]->GetAddressRange(&seg);
        if (kr == kIOReturnSuccess && (seg.address == 0 || seg.length < bytes)) kr = kIOReturnNoMemory;
        if (kr == kIOReturnSuccess) kr = CreateActionReadComplete(sizeof(uint32_t), &ivars->action[i]);
        if (kr != kIOReturnSuccess) { declined(s, slot, KP_DECLINE_SETUP, kr); KP_FAIL_START(kr); }
        ivars->addr[i] = (uint8_t *)seg.address;
        *(uint32_t *)ivars->action[i]->GetReference() = i;
    }
    ivars->nBuf = n;
    ivars->bufBytes = bytes;
    ivars->claimed = true;

    kp_register_service(slot, this);
    kp_slot_write_begin(s);
    w->present = 1;
    w->starts++;
    w->buffers = n;
    w->bufferBytes = bytes;
    w->lastStartTicks = mach_absolute_time();
    w->outstanding = 0;
    w->stalled = 0;
    kp_slot_write_end(s);
    kp_event_add(KP_EV_IF_CLAIMED, (uint16_t)slot, ifNumber);
    KPLog("interface %u claimed: ep 0x%02x maxpkt %u interval %u, %u buffers of %u bytes", (unsigned)ifNumber, (unsigned)epAddr,
          (unsigned)epMax, (unsigned)epInt, (unsigned)n, (unsigned)bytes);

    // Reads: every buffer is submitted once; each completion resubmits its own buffer (timeout 0: an interrupt endpoint needs it).
    kp_slot_write_begin(s);
    for (uint32_t i = 0; i < n; i++) {
        submit(ivars, w, i);
        if (i == 0) w->firstSubmitStatus = w->lastSubmitStatus;
    }
    kp_slot_write_end(s);
    return kIOReturnSuccess;
}

// ---------------------------------------------------------------------------------------------------------------
// Stop

kern_return_t IMPL(GDHubKeysProbeInterface, Stop)
{
    if (ivars->superStopped) return kIOReturnSuccess;               // a declined Start already ran the super Stop
    __atomic_store_n(&ivars->stopping, true, __ATOMIC_RELAXED);      // completions that are still queued return at once
    if (ivars->claimed) {
        KPSlot * s = &gKP.slot[ivars->slot];
        kp_unregister_service(ivars->slot, this);
        kp_slot_write_begin(s);
        s->w.present = 0;
        s->w.stops++;
        s->w.lastStopTicks = mach_absolute_time();
        kp_slot_write_end(s);
        kp_event_add(KP_EV_IF_STOP, (uint16_t)ivars->slot, 1);
        KPLog("interface slot %u stop", (unsigned)ivars->slot);
    } else if (ivars->slot != 0xFFFF) {
        kp_event_add(KP_EV_IF_STOP, (uint16_t)ivars->slot, 0);
    }
    // Close aborts every request on the interface (IOUSBHostInterface.iig). The async abort first, so nothing is left to complete into
    // freed buffers; then the session closes and the actions are cancelled so free() can run.
    if (ivars->pipe) ivars->pipe->Abort(kIOUSBAbortAsynchronous, kIOReturnAborted, nullptr);
    teardown(this, ivars);
    ivars->superStopped = true;
    return Stop(provider, SUPERDISPATCH);
}

// Mac sleep and wake (Q6, Q17): recorded only. The reads stay as they are; what the kernel does with them is what is being measured.
kern_return_t IMPL(GDHubKeysProbeInterface, SetPowerState)
{
    bool off = (powerFlags == kIOServicePowerCapabilityOff);
    KP_ASTORE(gKP.powered, off ? 0u : 1u);
    kp_event_add(KP_EV_POWER, (uint16_t)ivars->slot, (uint32_t)powerFlags);
    KPLog("interface SetPowerState flags=0x%x slot=%u", (unsigned)powerFlags, (unsigned)ivars->slot);
    return SetPowerState(powerFlags, SUPERDISPATCH);
}

// ---------------------------------------------------------------------------------------------------------------
// The packet path. No allocation, no lock, no log.

static inline uint32_t log2Bin(uint64_t us)
{
    if (us == 0) return 0;
    uint32_t b = 63u - (uint32_t)__builtin_clzll(us);
    return b >= KP_HIST_BINS ? KP_HIST_BINS - 1 : b;
}

void IMPL(GDHubKeysProbeInterface, ReadComplete)
{
    auto iv = ivars;
    if (__atomic_load_n(&iv->stopping, __ATOMIC_RELAXED)) return;
    uint32_t idx = *(uint32_t *)action->GetReference();
    if (idx >= iv->nBuf) return;
    KPSlot * s = &gKP.slot[iv->slot];
    kp_iface_wire * w = &s->w;
    bool again = true;
    kp_slot_write_begin(s);
    if (w->outstanding) w->outstanding--;
    if (status == kIOReturnSuccess) {
        iv->consec = 0;
        uint32_t n = actualByteCount > iv->bufBytes ? iv->bufBytes : actualByteCount;
        const uint8_t * p = iv->addr[idx];
        if (w->packets == 0) {
            w->firstPacketTicks = completionTimestamp;
            kp_event_add(KP_EV_FIRST_PACKET, (uint16_t)iv->slot, n);
        } else if (completionTimestamp >= w->lastPacketTicks) {
            uint64_t d = completionTimestamp - w->lastPacketTicks;
            w->deltaCount++;
            w->deltaSumTicks += d;
            if (w->deltaCount == 1 || d < w->deltaMinTicks) w->deltaMinTicks = d;
            if (d > w->deltaMaxTicks) w->deltaMaxTicks = d;
            w->deltaHist[log2Bin(d * iv->tbNumer / (iv->tbDenom * 1000ull))]++;
        }
        w->lastPacketTicks = completionTimestamp;
        w->packets++;
        w->bytes += n;
        if (n > 0) {
            uint32_t b0 = p[0];
            kp_report * r = &w->reports[b0 < KP_REPORT_BUCKETS - 1 ? b0 : KP_REPORT_BUCKETS - 1];
            if (r->count == 0 || n < r->minLen) r->minLen = n;
            if (n > r->maxLen) r->maxLen = n;
            r->count++;
            r->lastLen = n;
            r->lastFirstByte = b0;
            uint32_t m = n < KP_LAST_BYTES ? n : KP_LAST_BYTES;
            memcpy(r->last, p, m);
            if (m < KP_LAST_BYTES) memset(r->last + m, 0, KP_LAST_BYTES - m);
        }
    } else {
        w->errors++;
        if (status == kIOReturnAborted) w->aborted++;
        int slotFound = -1;
        for (int j = 0; j < KP_ERR_SLOTS; j++) if (w->errCount[j] && w->errCode[j] == (int32_t)status) { slotFound = j; break; }
        if (slotFound < 0) for (int j = 0; j < KP_ERR_SLOTS; j++) if (w->errCount[j] == 0) { w->errCode[j] = (int32_t)status; slotFound = j; break; }
        if (slotFound >= 0) w->errCount[slotFound]++; else w->errOther++;
        iv->consec++;
        if (iv->consec > w->consecErrMax) w->consecErrMax = iv->consec;
        if (iv->errEvents < KP_ERROR_EVENTS_MAX) { iv->errEvents++; kp_event_add(KP_EV_IO_ERROR, (uint16_t)iv->slot, (uint32_t)status); }
        // An abort is the end of the read; any other error is retried a few times and then given up. There is no clear-stall to try.
        if (status == kIOReturnAborted) again = false;
        else if (iv->consec >= KP_MAX_CONSECUTIVE_ERRORS) {
            again = false;
            w->stalled = 1;
            kp_event_add(KP_EV_STALLED, (uint16_t)iv->slot, (uint32_t)status);
        }
    }
    if (again) submit(iv, w, idx);
    kp_slot_write_end(s);
}
