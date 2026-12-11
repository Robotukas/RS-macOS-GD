// The keys root's user client. Patterns taken from GDHubVirtualHIDUserClient: the Team ID check in hello, the dispatch table
// with SDK-checked argument counts, and the structure output copied through the caller's descriptor.
#include "GDHubKeys.h"
#include "GDHubKeysUserClient.h"

struct GDHubKeysUserClient_IVars {
    IOService * root;               // the provider, retained by DriverKit until Stop; not retained here
    bool authorized, protocolOK;
    bool feedOwner;                 // this user client registered a feed (gk_feed_end on Stop only matters then, but it is harmless otherwise)
};

// Compares an entitlement held as an OSString by length and bytes (the real driver found strcmp unreliable here).
static bool entitlementEquals(OSDictionary * e, const char * key, const char * want, bool * present)
{
    OSString * v = OSDynamicCast(OSString, e->getObject(key));
    *present = (v != nullptr);
    if (!v) return false;
    size_t wantLen = strlen(want);
    if (v->getLength() != wantLen) return false;
    const char * got = v->getCStringNoCopy();
    return got && memcmp(got, want, wantLen) == 0;
}

// The Team-ID check: the caller must carry the team identifier and, when it has one, GDHub's application identifier.
static bool callerIsGDHub(GDHubKeysUserClient * self)
{
    OSDictionary * e = nullptr;
    if (self->CopyClientEntitlements(&e) != kIOReturnSuccess || !e) {
        GKLog("hello: caller has no entitlements");
        return false;
    }
    bool teamPresent = false, appPresent = false;
    bool teamOK = entitlementEquals(e, "com.apple.developer.team-identifier", GDHUB_TEAM_ID, &teamPresent);
    bool appOK  = entitlementEquals(e, "com.apple.application-identifier", GDHUB_APP_ID, &appPresent);
    bool ok = teamOK && (!appPresent || appOK);
    if (!ok) GKLog("hello: caller check failed: team present=%d ok=%d app present=%d ok=%d", (int)teamPresent, (int)teamOK, (int)appPresent, (int)appOK);
    e->release();
    return ok;
}

static kern_return_t sHello(OSObject * target, void * reference, IOUserClientMethodArguments * a)
{
    (void)reference;
    auto uc = OSRequiredCast(GDHubKeysUserClient, target);
    auto iv = uc->ivars;
    if (!iv->authorized) {
        if (!callerIsGDHub(uc)) {
            GKLog("hello: refused, caller is not team %{public}s (0x%x)", GDHUB_TEAM_ID, (unsigned)kIOReturnNotPermitted);
            return kIOReturnNotPermitted;
        }
        iv->authorized = true;
    }
    iv->protocolOK = (a->scalarInput[0] == GK_PROTOCOL_VERSION);
    a->scalarOutput[0] = GK_PROTOCOL_VERSION;
    a->scalarOutput[1] = (uint64_t)GDHUB_DEXT_BUILD;
    a->scalarOutput[2] = (uint64_t)getpid();
    a->scalarOutput[3] = GK_ALOAD(gGK.nonce);
    a->scalarOutputCount = 4;
    return kIOReturnSuccess;
}

// arm: interface mask, buffers, lease ms, expected bcdDevice (0 = not checked), expected interface-1 report descriptor length (0 = not checked). Calling it
// again is the renewal: the lease runs from now. The arm is state under the process lock (gk_arm); it is read at each Start, never on the packet path.
static kern_return_t sArm(OSObject * target, void * reference, IOUserClientMethodArguments * a)
{
    (void)target; (void)reference;
    for (uint32_t i = 0; i < 5; i++) if (a->scalarInput[i] > 0xFFFFFFFFull) return kIOReturnBadArgument;
    uint32_t mask = (uint32_t)a->scalarInput[0], buffers = (uint32_t)a->scalarInput[1], lease = (uint32_t)a->scalarInput[2];
    uint32_t bcd = (uint32_t)a->scalarInput[3], desc = (uint32_t)a->scalarInput[4];
    if (gkc_arm_validate(mask, buffers, lease, bcd, desc) != GKC_OK) return kIOReturnBadArgument;
    a->scalarOutput[0] = gk_arm(mask, buffers, lease, bcd, desc);
    a->scalarOutputCount = 1;
    return kIOReturnSuccess;
}

static kern_return_t sDisarm(OSObject * target, void * reference, IOUserClientMethodArguments * a)
{
    (void)target; (void)reference; (void)a;
    gk_disarm();
    return kIOReturnSuccess;
}

// Copies `n` bytes into the caller's structure output (a descriptor to map, or an OSData the OS releases).
static kern_return_t copyOut(IOUserClientMethodArguments * a, const uint8_t * buf, size_t n)
{
    if (a->structureOutputDescriptor) {
        IOMemoryMap * map = nullptr;
        kern_return_t kr = a->structureOutputDescriptor->CreateMapping(0, 0, 0, 0, 0, &map);
        if (kr != kIOReturnSuccess || !map) return kr != kIOReturnSuccess ? kr : kIOReturnError;
        size_t room = (size_t)map->GetLength();
        memcpy((void *)map->GetAddress(), buf, n < room ? n : room);
        map->release();
        return kIOReturnSuccess;
    }
    OSData * out = OSData::withBytes(buf, (uint32_t)n);
    if (!out) return kIOReturnNoMemory;
    a->structureOutput = out;                                    // released by the OS
    return kIOReturnSuccess;
}

static kern_return_t sStatus(OSObject * target, void * reference, IOUserClientMethodArguments * a)
{
    (void)target; (void)reference;
    uint8_t buf[GK_STATUS_SIZE];
    gk_build_status(buf);
    return copyOut(a, buf, GK_STATUS_SIZE);
}

// The main driver's devTerminate pattern (GDHUB_DEV_TERMINATE, DEBUG-only), for this process: interface services first (a Start from now on
// declines), then the root, so the process can exit and a replacement build can start without a reboot (T0 finding: the old code keeps running
// otherwise). The main driver's own devTerminate does not reach this process (K2 makes it).
static kern_return_t sTerminate(OSObject * target, void * reference, IOUserClientMethodArguments * a)
{
    (void)reference; (void)a;
#if GDHUB_DEV_TERMINATE
    auto uc = OSRequiredCast(GDHubKeysUserClient, target);
    gk_event_add(GK_EV_TERMINATE, 0xFFFF, 0);
    GKLog("terminate: interface services, then the root");
    gk_terminate_services();
    kern_return_t kr = uc->ivars->root ? uc->ivars->root->Terminate(0) : kIOReturnNotReady;
    GKLog("terminate: root Terminate returned 0x%x", (unsigned)kr);
    return kr;
#else
    (void)target;
    return kIOReturnUnsupported;
#endif
}

// registerFeed (asynchronous): the caller's completion is kept (retained) as the feed; a new one replaces the old one; the feed ends when this user
// client stops. Each pushed report arrives through it as 8 words (GDHubKeysProtocol.h). Nothing is sent from this call itself.
static kern_return_t sRegisterFeed(OSObject * target, void * reference, IOUserClientMethodArguments * a)
{
    (void)reference;
    auto uc = OSRequiredCast(GDHubKeysUserClient, target);
    if (!a->completion) return kIOReturnBadArgument;
    gk_feed_set(uc, a->completion);
    uc->ivars->feedOwner = true;
    return kIOReturnSuccess;
}

// setMasks: slot, report ID, then the 32 mask bytes as four little-endian words. All zero removes the mask. Applied by the interface's own queue.
static kern_return_t sSetMasks(OSObject * target, void * reference, IOUserClientMethodArguments * a)
{
    (void)target; (void)reference;
    uint64_t slot = a->scalarInput[0], id = a->scalarInput[1];
    if (slot >= GK_SLOT_COUNT || id >= GK_REPORT_IDS) return kIOReturnBadArgument;
    uint8_t mask[GK_PAYLOAD_BYTES];
    for (uint32_t i = 0; i < GK_PAYLOAD_BYTES; i++) mask[i] = (uint8_t)(a->scalarInput[2 + i / 8] >> (8u * (i % 8u)));
    gk_set_masks((uint32_t)slot, (uint32_t)id, mask);
    return kIOReturnSuccess;
}

static kern_return_t sSnapshot(OSObject * target, void * reference, IOUserClientMethodArguments * a)
{
    (void)target; (void)reference;
    uint8_t buf[GK_SNAP_SIZE];
    gk_build_snapshot(buf);
    return copyOut(a, buf, GK_SNAP_SIZE);
}

// kick: reads only. Each claimed interface in the mask clears its stall and error run and submits every read that is not in flight, on its own queue.
static kern_return_t sKick(OSObject * target, void * reference, IOUserClientMethodArguments * a)
{
    (void)target; (void)reference;
    uint64_t mask = a->scalarInput[0];
    if (mask == 0 || (mask & ~(uint64_t)GK_MASK_ALL) != 0) return kIOReturnBadArgument;
    a->scalarOutput[0] = gk_kick((uint32_t)mask);
    a->scalarOutputCount = 1;
    return kIOReturnSuccess;
}

// Positional, in selector order. Columns: function, checkCompletionExists, checkScalarInputCount, checkStructureInputSize,
// checkScalarOutputCount, checkStructureOutputSize.
static const IOUserClientMethodDispatch sMethods[GK_SEL_COUNT] = {
    /* 0 hello        */ { sHello,        0, 1, 0, 4, 0 },
    /* 1 arm          */ { sArm,          0, 5, 0, 1, 0 },
    /* 2 disarm       */ { sDisarm,       0, 0, 0, 0, 0 },
    /* 3 status       */ { sStatus,       0, 0, 0, 0, kIOUserClientVariableStructureSize },
    /* 4 terminate    */ { sTerminate,    0, 0, 0, 0, 0 },
    /* 5 registerFeed */ { sRegisterFeed, 1, 0, 0, 0, 0 },
    /* 6 setMasks     */ { sSetMasks,     0, 6, 0, 0, 0 },
    /* 7 snapshot     */ { sSnapshot,     0, 0, 0, 0, kIOUserClientVariableStructureSize },
    /* 8 kick         */ { sKick,         0, 1, 0, 1, 0 },
};

bool GDHubKeysUserClient::init()
{
    if (!super::init()) return false;
    ivars = IONewZero(GDHubKeysUserClient_IVars, 1);
    return ivars != nullptr;
}

void GDHubKeysUserClient::free()
{
    IOSafeDeleteNULL(ivars, GDHubKeysUserClient_IVars, 1);
    super::free();
}

kern_return_t IMPL(GDHubKeysUserClient, Start)
{
    kern_return_t kr = Start(provider, SUPERDISPATCH);
    if (kr != kIOReturnSuccess) return kr;
    ivars->root = provider;
    gk_event_add(GK_EV_USER_CLIENT, 0xFFFF, 1);
    GKLog("client start");
    return kIOReturnSuccess;
}

kern_return_t IMPL(GDHubKeysUserClient, Stop)
{
    if (ivars->feedOwner) gk_feed_end(this);                      // the feed ends with the user client that registered it, on every service's own queue
    gk_event_add(GK_EV_USER_CLIENT, 0xFFFF, 0);
    GKLog("client stop");
    return Stop(provider, SUPERDISPATCH);
}

kern_return_t GDHubKeysUserClient::ExternalMethod(uint64_t selector, IOUserClientMethodArguments * arguments,
                                                       const IOUserClientMethodDispatch * dispatch,
                                                       OSObject * target, void * reference)
{
    (void)dispatch; (void)target; (void)reference;
    if (selector >= GK_SEL_COUNT) return kIOReturnBadArgument;
    if (selector != GK_SEL_HELLO) {
        if (!ivars->authorized) return kIOReturnNotPermitted;
        // terminate is let through for an authorized caller whatever protocol it asked for (selector 4 never changes): a newer or older app must be able to
        // end this process before a driver update. Every other selector needs the version this driver speaks.
        if (!ivars->protocolOK && selector != GK_SEL_TERMINATE) return kIOReturnUnsupported;
    }
    return super::ExternalMethod(selector, arguments, &sMethods[selector], this, nullptr);
}
