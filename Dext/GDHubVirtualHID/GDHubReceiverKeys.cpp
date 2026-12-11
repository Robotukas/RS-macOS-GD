// The keys driver's USB interface service. See GDHubKeys.h for the rules: it only READS.
//
// Queue: Start, Stop and every ReadComplete run on this service's default queue, which is serial, so the slot's counters have one writer (the status
// selector reads them with relaxed loads and no lock). Everything the other queues want from this service (a feed, masks, a kick, power back) arrives as a
// DispatchAsync block onto that same queue (gk_service_poke), so the feed, the dedupe state and the in-flight bits are touched by this queue only.
//
// The packet path (ReadComplete, submitRead, noteError) allocates nothing, takes no lock, logs nothing and reads no clock: it counts, decides with the core
// (GDHubKeysCore.c), copies at most 32 bytes into the snapshot, hands a report that matters to the feed, and submits the buffer again.
#include "GDHubKeys.h"
#include "GDHubReceiverKeys.h"

struct GDHubReceiverKeys_IVars {
    IOUSBHostInterface * itf;                       // +1, released in free()
    IOUSBHostPipe * pipe;                           // +1 from CopyPipe
    IODispatchQueue * queue;                        // +1, this service's default queue (for gk_service_poke); released in free()
    IOBufferMemoryDescriptor * buf[GK_MAX_BUFFERS];
    uint8_t * addr[GK_MAX_BUFFERS];
    OSAction * action[GK_MAX_BUFFERS];
    uint32_t nBuf, bufBytes;
    uint32_t slot;                                  // GK_SLOT_*; 0xFFFF until the descriptor has been read
    uint32_t consec, errEvents, cutEvents, cutLife;
    uint32_t inflight;                              // one bit per buffer that is submitted and has not completed: a buffer is never submitted twice
    uint32_t pushedLife;                            // reports handed to the feed since this Start
    IOUserClient * feedUC;                          // +1 each; this queue only (set by Start and by a feed poke)
    OSAction * feedAction;
    gkc_dedupe dedupe;                              // this queue only (interface 1)
    bool opened, claimed, stopping, superStopped;   // `stopping` is atomic
};

bool GDHubReceiverKeys::init()
{
    if (!super::init()) return false;
    ivars = IONewZero(GDHubReceiverKeys_IVars, 1);
    if (!ivars) return false;
    ivars->slot = 0xFFFF;
    return true;
}

static void dropFeed(GDHubReceiverKeys_IVars * iv)
{
    OSSafeReleaseNULL(iv->feedAction);
    OSSafeReleaseNULL(iv->feedUC);
}

// An OSAction retains its target until it is cancelled (OSAction.iig), so Stop cancels the actions; free() then runs.
void GDHubReceiverKeys::free()
{
    if (ivars) {
        for (uint32_t i = 0; i < GK_MAX_BUFFERS; i++) {
            OSSafeReleaseNULL(ivars->action[i]);
            OSSafeReleaseNULL(ivars->buf[i]);
        }
        dropFeed(ivars);
        OSSafeReleaseNULL(ivars->pipe);
        OSSafeReleaseNULL(ivars->queue);
        OSSafeReleaseNULL(ivars->itf);
    }
    IOSafeDeleteNULL(ivars, GDHubReceiverKeys_IVars, 1);
    super::free();
}

// ---------------------------------------------------------------------------------------------------------------
// Read bookkeeping and the one place a read is submitted (Start, a completion, a restart): a buffer that is already in flight is never submitted again.

static void noteError(gk_iface_wire * w, int32_t status)
{
    int found = -1;
    for (int j = 0; j < GK_ERR_SLOTS; j++) if (GK_ALOAD(w->errCount[j]) && GK_ALOAD(w->errCode[j]) == status) { found = j; break; }
    if (found < 0) for (int j = 0; j < GK_ERR_SLOTS; j++) if (GK_ALOAD(w->errCount[j]) == 0) { GK_ASTORE(w->errCode[j], status); found = j; break; }
    if (found >= 0) GK_INC(w->errCount[found]); else GK_INC(w->errOther);
}

// readsIdle: a claimed, powered, not stopping interface with no read in flight (a cut read, or a submit that failed, was the last one). The engine kicks on it.
static void noteIdle(GDHubReceiverKeys_IVars * iv, gk_iface_wire * w)
{
    if (iv->claimed && iv->inflight == 0 && GK_ALOAD(gGK.powered) && !__atomic_load_n(&iv->stopping, __ATOMIC_RELAXED)) GK_ASTORE(w->readsIdle, 1u);
}

// A submit that failed counts like a read that failed: it goes into the run (consec), it is recorded, and GK_MAX_CONSECUTIVE_ERRORS in a row stall the
// interface, so the status never shows a held interface with nothing in flight and `stalled` 0. A submit refused because the link or the power went
// away (the core's cut rule), or because the driver's own Stop is running, is not a fault: it is only recorded (and readsIdle says so).
static void noteSubmitFailed(GDHubReceiverKeys_IVars * iv, gk_iface_wire * w, kern_return_t kr)
{
    int32_t status = (int32_t)kr;
    uint32_t run = iv->consec;
    uint32_t act = gkc_read_outcome(status, __atomic_load_n(&iv->stopping, __ATOMIC_RELAXED) ? 1u : 0u, GK_ALOAD(gGK.powered), iv->consec, &run);
    if (iv->errEvents < GK_ERROR_EVENTS_MAX) { iv->errEvents++; gk_event_add(GK_EV_SUBMIT_FAILED, (uint16_t)iv->slot, (uint32_t)kr); }
    if (act == GKC_READ_NONE) return;
    GK_INC(w->errors);
    noteError(w, status);
    if (act != GKC_READ_CUT) {
        iv->consec = run;
        if (run > GK_ALOAD(w->consecErrMax)) GK_ASTORE(w->consecErrMax, run);
        if (act == GKC_READ_STALL) {
            GK_ASTORE(w->stalled, 1u);
            gk_event_add(GK_EV_STALLED, (uint16_t)iv->slot, (uint32_t)status);
        }
    }
    noteIdle(iv, w);
}

static kern_return_t submitRead(GDHubReceiverKeys_IVars * iv, gk_iface_wire * w, uint32_t idx)
{
    if (idx >= iv->nBuf || !iv->pipe) return kIOReturnNotReady;
    uint32_t bit = 1u << idx;
    if (iv->inflight & bit) return kIOReturnBusy;
    kern_return_t kr = iv->pipe->AsyncIO(iv->buf[idx], iv->bufBytes, iv->action[idx], 0);
    GK_ASTORE(w->lastSubmitStatus, (int32_t)kr);
    if (kr == kIOReturnSuccess) {
        iv->inflight |= bit;
        GK_ASTORE(w->outstanding, (uint32_t)__builtin_popcount(iv->inflight));
        GK_ASTORE(w->inflightMask, iv->inflight);
        GK_ASTORE(w->readsIdle, 0u);
    } else {
        noteSubmitFailed(iv, w, kr);
    }
    return kr;
}

// ---------------------------------------------------------------------------------------------------------------
// Start

// A declined or failed Start undoes the super Start (the documented pattern; T0.2 measured that Apple's driver then attaches).
#define GK_FAIL_START(kr) do { teardown(this, ivars); ivars->superStopped = true; Stop(provider, SUPERDISPATCH); return (kr); } while (0)

static void teardown(GDHubReceiverKeys * self, GDHubReceiverKeys_IVars * iv)
{
    for (uint32_t i = 0; i < GK_MAX_BUFFERS; i++) {
        if (iv->action[i]) iv->action[i]->Cancel(^{});
        OSSafeReleaseNULL(iv->action[i]);
        OSSafeReleaseNULL(iv->buf[i]);
        iv->addr[i] = nullptr;
    }
    dropFeed(iv);
    OSSafeReleaseNULL(iv->pipe);
    if (iv->opened && iv->itf) { iv->itf->Close(self, 0); iv->opened = false; }
}

static void declined(GKSlot * s, uint32_t slotIdx, uint32_t why, kern_return_t kr)
{
    if (s) {
        GK_INC(s->w.declines);
        GK_ASTORE(s->w.lastDecline, why);
    }
    gk_event_add(GK_EV_IF_DECLINED, (uint16_t)slotIdx, why);
    GKLog("interface start declined: slot %u reason %u (0x%x)", (unsigned)slotIdx, (unsigned)why, (unsigned)kr);
}

kern_return_t IMPL(GDHubReceiverKeys, Start)
{
    kern_return_t kr = Start(provider, SUPERDISPATCH);
    if (kr != kIOReturnSuccess) { GKLog("interface start: super Start failed 0x%x", (unsigned)kr); return kr; }
    ivars->itf = OSDynamicCast(IOUSBHostInterface, provider);
    if (!ivars->itf) { declined(nullptr, 0xFFFF, GK_DECLINE_PROVIDER, kIOReturnBadArgument); GK_FAIL_START(kIOReturnBadArgument); }
    ivars->itf->retain();

    // The configuration descriptor is the host's cached copy (no bus traffic). Read it for every Start, declined or not: it is the
    // K0 gap (endpoint address, bInterval, wMaxPacketSize) and reading it claims nothing.
    const IOUSBConfigurationDescriptor * cfg = ivars->itf->CopyConfigurationDescriptor();
    const IOUSBInterfaceDescriptor * ifd = cfg ? ivars->itf->GetInterfaceDescriptor(cfg) : nullptr;
    if (!cfg || !ifd) {
        if (cfg) IOUSBHostFreeDescriptor(cfg);
        declined(nullptr, 0xFFFF, GK_DECLINE_SETUP, kIOReturnNotFound);
        GK_FAIL_START(kIOReturnNotFound);
    }
    uint32_t ifNumber = ifd->bInterfaceNumber;
    uint32_t slot = ifNumber == 1 ? GK_SLOT_IF1 : (ifNumber == 5 ? GK_SLOT_IF5 : 0xFFFF);
    if (slot == 0xFFFF) {
        IOUSBHostFreeDescriptor(cfg);
        declined(nullptr, 0xFFFF, GK_DECLINE_PROVIDER, kIOReturnBadArgument);
        GK_FAIL_START(kIOReturnBadArgument);
    }
    ivars->slot = slot;
    GKSlot * s = &gGK.slot[slot];
    gk_iface_wire * w = &s->w;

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
    // The receiver's firmware (bcdDevice) from the interface's own registry properties (the USB interface nub carries it; the device object is never
    // touched), read only when the arm lists this interface (a declined Start in shared mode reads nothing extra). A missing property is 0: the gate
    // treats a non-zero expected firmware as a mismatch and declines. Interface 1's HID report descriptor length comes from the cached configuration
    // descriptor. Neither goes on the bus; both are recorded even when the Start declines.
    uint32_t bcd = 0;
    if (gk_slot_listed(slot)) {
        OSDictionary * props = nullptr;
        if (ivars->itf->CopyProperties(&props) == kIOReturnSuccess && props) {
            bcd = (uint32_t)OSDictionaryGetUInt64Value(props, "bcdDevice");
            props->release();
        }
    }
    uint32_t descLen = slot == GK_SLOT_IF1 ? gkc_hid_report_desc_len((const uint8_t *)cfg, cfg->wTotalLength, ifNumber) : 0;

    GK_ASTORE(w->ifNumber, ifNumber);
    GK_ASTORE(w->pid, (uint32_t)getpid());
    GK_ASTORE(w->cfgTotalLength, (uint32_t)cfg->wTotalLength);
    GK_ASTORE(w->cfgValue, (uint32_t)cfg->bConfigurationValue);
    GK_ASTORE(w->ifClass, (uint32_t)ifd->bInterfaceClass);
    GK_ASTORE(w->ifSubClass, (uint32_t)ifd->bInterfaceSubClass);
    GK_ASTORE(w->ifProtocol, (uint32_t)ifd->bInterfaceProtocol);
    GK_ASTORE(w->numEndpoints, (uint32_t)ifd->bNumEndpoints);
    GK_ASTORE(w->altSetting, (uint32_t)ifd->bAlternateSetting);
    GK_ASTORE(w->epAddress, epAddr);
    GK_ASTORE(w->epAttributes, epAttr);
    GK_ASTORE(w->epMaxPacket, epMax);
    GK_ASTORE(w->epInterval, epInt);
    GK_ASTORE(w->inEndpoints, inCount);
    GK_ASTORE(w->outEndpoints, outCount);
    GK_ASTORE(w->bcdDevice, bcd);
    GK_ASTORE(w->reportDescLen, descLen);
    IOUSBHostFreeDescriptor(cfg);

    // The gate: claim only while armed for this interface, with a live lease, the armed firmware and descriptor, and not terminating or a decline
    // build. Declined before anything is opened.
    gkc_arm arm = {};
    uint32_t why = gk_gate(slot, bcd, descLen, &arm);
    if (why != GK_DECLINE_NONE) { declined(s, slot, why, kIOReturnUnsupported); GK_FAIL_START(kIOReturnUnsupported); }
    if (epAddr == 0) { declined(s, slot, GK_DECLINE_NO_ENDPOINT, kIOReturnNotFound); GK_FAIL_START(kIOReturnNotFound); }
    kr = CopyDispatchQueue(kIOServiceDefaultQueueName, &ivars->queue);
    if (kr != kIOReturnSuccess || !ivars->queue) { declined(s, slot, GK_DECLINE_SETUP, kr); GK_FAIL_START(kr != kIOReturnSuccess ? kr : kIOReturnNoResources); }

    // Open the interface (a session only: no alternate-setting option, so no SET_INTERFACE).
    kr = ivars->itf->Open(this, 0, nullptr);
    GK_ASTORE(w->openStatus, (int32_t)kr);
    if (kr != kIOReturnSuccess) {
        gk_event_add(GK_EV_OPEN_FAILED, (uint16_t)slot, (uint32_t)kr);
        declined(s, slot, GK_DECLINE_OPEN, kr);
        GK_FAIL_START(kr);
    }
    ivars->opened = true;

    // The one pipe: the interrupt IN endpoint found above. Never another address.
    kr = ivars->itf->CopyPipe((uint8_t)epAddr, &ivars->pipe);
    GK_ASTORE(w->copyPipeStatus, (int32_t)kr);
    if (kr != kIOReturnSuccess || !ivars->pipe) { declined(s, slot, GK_DECLINE_SETUP, kr); GK_FAIL_START(kr != kIOReturnSuccess ? kr : kIOReturnNoDevice); }

    uint32_t n = arm.buffers;
    if (n < 1) n = 1;
    if (n > GK_MAX_BUFFERS) n = GK_MAX_BUFFERS;
    uint32_t bytes = epMax < 8 ? 8 : (epMax > 1024 ? 1024 : epMax);
    for (uint32_t i = 0; i < n; i++) {
        IOAddressSegment seg = {};
        kr = ivars->itf->CreateIOBuffer(kIOMemoryDirectionIn, bytes, &ivars->buf[i]);
        if (kr == kIOReturnSuccess && ivars->buf[i]) kr = ivars->buf[i]->SetLength(bytes);
        if (kr == kIOReturnSuccess) kr = ivars->buf[i]->GetAddressRange(&seg);
        if (kr == kIOReturnSuccess && (seg.address == 0 || seg.length < bytes)) kr = kIOReturnNoMemory;
        if (kr == kIOReturnSuccess) kr = CreateActionReadComplete(sizeof(uint32_t), &ivars->action[i]);
        if (kr != kIOReturnSuccess) { declined(s, slot, GK_DECLINE_SETUP, kr); GK_FAIL_START(kr); }
        ivars->addr[i] = (uint8_t *)seg.address;
        *(uint32_t *)ivars->action[i]->GetReference() = i;
    }
    ivars->nBuf = n;
    ivars->bufBytes = bytes;
    ivars->claimed = true;

    // A fresh claim starts from nothing held: the dedupe has no last report, and (interface 1) the snapshot is empty, so the engine never sees a key
    // that was down before the link went away. The push sequence is not reset: it counts while the process lives.
    gkc_dedupe_reset(&ivars->dedupe);
    ivars->pushedLife = 0;                      // "first" is the first push after THIS claim: it is never set again by a feed change
    if (slot == GK_SLOT_IF1) gkc_snap_clear(&gGK.snap[GK_SLOT_IF1]);
    // Registered and given the current feed and masks in one step under the lock: a feed registered later reaches this queue as a poke.
    GKFeedCopy fc;
    gk_register_service(slot, this, &fc);
    ivars->feedUC = fc.uc;
    ivars->feedAction = fc.action;
    gkc_dedupe_set_masks(&ivars->dedupe, &fc.masks);

    GK_INC(w->starts);
    GK_ASTORE(w->present, 1u);
    GK_ASTORE(w->buffers, n);
    GK_ASTORE(w->bufferBytes, bytes);
    GK_ASTORE(w->lastStartTicks, mach_absolute_time());
    GK_ASTORE(w->outstanding, 0u);
    GK_ASTORE(w->inflightMask, 0u);
    GK_ASTORE(w->stalled, 0u);
    GK_ASTORE(w->readsIdle, 0u);
    gk_event_add(GK_EV_IF_CLAIMED, (uint16_t)slot, ifNumber);
    GKLog("interface %u claimed: ep 0x%02x maxpkt %u interval %u, %u buffers of %u bytes", (unsigned)ifNumber, (unsigned)epAddr,
          (unsigned)epMax, (unsigned)epInt, (unsigned)n, (unsigned)bytes);

    // Reads: every buffer is submitted once; each completion submits its own buffer again (timeout 0: an interrupt endpoint needs it).
    for (uint32_t i = 0; i < n; i++) {
        submitRead(ivars, w, i);
        if (i == 0) GK_ASTORE(w->firstSubmitStatus, GK_ALOAD(w->lastSubmitStatus));
    }
    return kIOReturnSuccess;
}

// ---------------------------------------------------------------------------------------------------------------
// Stop

kern_return_t IMPL(GDHubReceiverKeys, Stop)
{
    if (ivars->superStopped) return kIOReturnSuccess;               // a declined Start already ran the super Stop
    __atomic_store_n(&ivars->stopping, true, __ATOMIC_RELAXED);      // completions that are still queued return at once
    if (ivars->claimed) {
        GKSlot * s = &gGK.slot[ivars->slot];
        // A late Stop of an old instance must not undo a newer claim of the same slot: the per-claim fields (present, the snapshot, the counters of the
        // link) are touched only while this service is still the slot's service. gk_unregister_service says so (under the lock, in the same step).
        if (gk_unregister_service(ivars->slot, this)) {
            GK_ASTORE(s->w.present, 0u);
            GK_ASTORE(s->w.readsIdle, 0u);
            GK_INC(s->w.stops);
            GK_ASTORE(s->w.lastStopTicks, mach_absolute_time());
            GK_ADD(s->w.endOfLinkReads, (uint64_t)ivars->cutLife);   // the reads cut before this Stop were the end of a link, not a fault
            if (ivars->slot == GK_SLOT_IF1) gkc_snap_clear(&gGK.snap[GK_SLOT_IF1]);   // a snapshot taken between links is empty
        }
        gk_event_add(GK_EV_IF_STOP, (uint16_t)ivars->slot, 1);
        GKLog("interface slot %u stop", (unsigned)ivars->slot);
    } else if (ivars->slot != 0xFFFF) {
        gk_event_add(GK_EV_IF_STOP, (uint16_t)ivars->slot, 0);
    }
    // Close aborts every request on the interface (IOUSBHostInterface.iig). The async abort first, so nothing is left to complete into
    // freed buffers; then the session closes and the actions are cancelled so free() can run.
    if (ivars->pipe) ivars->pipe->Abort(kIOUSBAbortAsynchronous, kIOReturnAborted, nullptr);
    teardown(this, ivars);
    ivars->superStopped = true;
    return Stop(provider, SUPERDISPATCH);
}

// ---------------------------------------------------------------------------------------------------------------
// Pokes from other queues. Each one is a DispatchAsync block onto this service's own queue; nothing here touches the bus except submitting reads.

static void restartReads(GDHubReceiverKeys_IVars * iv, gk_iface_wire * w, uint32_t reason)
{
    uint32_t n = 0;
    for (uint32_t i = 0; i < iv->nBuf; i++) {
        if (submitRead(iv, w, i) == kIOReturnSuccess) n++;          // a buffer that is in flight is skipped by submitRead
    }
    if (n) {
        GK_INC(w->restarts);
        gk_event_add(GK_EV_READS_RESTARTED, (uint16_t)iv->slot, (reason << 8) | n);
    }
}

// Runs on this service's queue.
static void applyPoke(GDHubReceiverKeys_IVars * iv, uint32_t what)
{
    if (__atomic_load_n(&iv->stopping, __ATOMIC_RELAXED) || !iv->claimed) return;
    gk_iface_wire * w = &gGK.slot[iv->slot].w;
    if (what & (GK_POKE_FEED | GK_POKE_MASKS)) {
        GKFeedCopy fc;
        gk_copy_state(iv->slot, &fc);
        if (what & GK_POKE_MASKS) gkc_dedupe_set_masks(&iv->dedupe, &fc.masks);
        if (what & GK_POKE_FEED) {
            IOUserClient * oldUC = iv->feedUC;
            OSAction * oldAction = iv->feedAction;
            iv->feedUC = fc.uc;
            iv->feedAction = fc.action;
            if (oldAction) oldAction->release();
            if (oldUC) oldUC->release();
        } else {
            if (fc.action) fc.action->release();
            if (fc.uc) fc.uc->release();
        }
    }
    if (what & GK_POKE_KICK) {
        GK_INC(w->kicks);
        iv->consec = 0;
        GK_ASTORE(w->stalled, 0u);
        restartReads(iv, w, GK_RESTART_KICK);
    }
    if (what & GK_POKE_POWER) restartReads(iv, w, GK_RESTART_POWER);   // every buffer that is not in flight, even if an earlier one stalled
}

void gk_service_poke(OSObject * svc, uint32_t what)
{
    GDHubReceiverKeys * self = OSDynamicCast(GDHubReceiverKeys, svc);
    if (!self || !self->ivars || !self->ivars->queue) return;
    IODispatchQueue * q = self->ivars->queue;
    self->retain();
    q->DispatchAsync(^{
        applyPoke(self->ivars, what);
        self->release();
    });
}

// Mac sleep and wake (Q6, Q17): the reads stay as they are (a read the kernel cut is counted, not retried); when power comes back the reads that were cut
// are submitted again on this service's queue. A Stop, if one follows, is the normal end of a link.
kern_return_t IMPL(GDHubReceiverKeys, SetPowerState)
{
    bool off = (powerFlags == kIOServicePowerCapabilityOff);
    GK_ASTORE(gGK.powered, off ? 0u : 1u);
    gk_event_add(GK_EV_POWER, (uint16_t)ivars->slot, (uint32_t)powerFlags);
    GKLog("interface SetPowerState flags=0x%x slot=%u", (unsigned)powerFlags, (unsigned)ivars->slot);
    if (!off) gk_service_poke(this, GK_POKE_POWER);
    return SetPowerState(powerFlags, SUPERDISPATCH);
}

// ---------------------------------------------------------------------------------------------------------------
// The packet path. No allocation, no lock, no log, no clock.

void IMPL(GDHubReceiverKeys, ReadComplete)
{
    auto iv = ivars;
    uint32_t idx = *(uint32_t *)action->GetReference();
    if (idx >= iv->nBuf) return;
    uint32_t run = iv->consec;
    uint32_t act = gkc_read_outcome(status, __atomic_load_n(&iv->stopping, __ATOMIC_RELAXED) ? 1u : 0u, GK_ALOAD(gGK.powered), iv->consec, &run);
    if (act == GKC_READ_NONE) return;                                // the driver's own Stop ended this read: nothing
    GKSlot * s = &gGK.slot[iv->slot];
    gk_iface_wire * w = &s->w;
    iv->inflight &= ~(1u << idx);
    GK_ASTORE(w->outstanding, (uint32_t)__builtin_popcount(iv->inflight));
    GK_ASTORE(w->inflightMask, iv->inflight);
    iv->consec = run;
    if (act == GKC_READ_RESUBMIT) {
        if (GK_ALOAD(w->stalled)) GK_ASTORE(w->stalled, 0u);        // a good read ends a stall (another buffer, started by a kick or a power-on)
        uint32_t n = actualByteCount > iv->bufBytes ? iv->bufBytes : actualByteCount;
        const uint8_t * p = iv->addr[idx];
        if (GK_ALOAD(w->packets) == 0) {
            GK_ASTORE(w->firstPacketTicks, completionTimestamp);
            gk_event_add(GK_EV_FIRST_PACKET, (uint16_t)iv->slot, n);
        }
        GK_ASTORE(w->lastPacketTicks, completionTimestamp);
        GK_INC(w->packets);
        GK_ADD(w->bytes, (uint64_t)n);
        if (n > 0) {
            uint32_t id = p[0];
            GK_INC(w->reportCount[id < GK_REPORT_IDS - 1 ? id : GK_REPORT_IDS - 1]);
            if (iv->slot == GK_SLOT_IF1) {                           // interface 5 only counts
                if (gkc_dedupe_decide(&iv->dedupe, p, n)) {
                    uint64_t seq = gkc_snap_record(&gGK.snap[GK_SLOT_IF1], id, p, n, completionTimestamp);
                    GK_ASTORE(w->pushSeq, seq);
                    if (iv->feedUC) {
                        uint64_t words[kIOUserClientAsyncArgumentsCountMax] = {};
                        gkc_push_pack(words, GK_SLOT_IF1, id, n, iv->pushedLife == 0 ? GKC_PUSH_FLAG_FIRST : 0u, seq, completionTimestamp, GK_ALOAD(gGK.nonce), p);
                        iv->feedUC->AsyncCompletion(iv->feedAction, kIOReturnSuccess, words, GKC_PUSH_WORDS);
                        iv->pushedLife++;
                        GK_INC(w->pushes);
                    }
                } else {
                    GK_INC(w->dedupeSkips);
                }
            }
        }
        submitRead(iv, w, idx);
        return;
    }
    // Anything but a good read: counted, and then one of three things.
    GK_INC(w->errors);
    noteError(w, status);
    if (act == GKC_READ_CUT) {
        // The link or the power went away (a switch-off, a Mac sleep): not resubmitted now, never a fault. If a Stop follows it is the end of a link;
        // if none does, the reads start again at power-on or on a kick.
        GK_INC(w->cutReads);
        iv->cutLife++;
        if (iv->cutEvents < GK_ERROR_EVENTS_MAX) { iv->cutEvents++; gk_event_add(GK_EV_READS_CUT, (uint16_t)iv->slot, (uint32_t)status); }
        noteIdle(iv, w);                                            // the last read cut on a powered interface that is not stopping: the engine will kick
        return;
    }
    if (run > GK_ALOAD(w->consecErrMax)) GK_ASTORE(w->consecErrMax, run);
    if (iv->errEvents < GK_ERROR_EVENTS_MAX) { iv->errEvents++; gk_event_add(GK_EV_IO_ERROR, (uint16_t)iv->slot, (uint32_t)status); }
    if (act == GKC_READ_STALL) {
        // GK_MAX_CONSECUTIVE_ERRORS in a row: the reads stop and the status says so. The driver never clears a stall itself (that would send a
        // request to the controller); a kick starts the reads again.
        GK_ASTORE(w->stalled, 1u);
        gk_event_add(GK_EV_STALLED, (uint16_t)iv->slot, (uint32_t)status);
        noteIdle(iv, w);
        return;
    }
    GK_INC(w->retriedErrors);
    submitRead(iv, w, idx);
}
