// The keys root's user client. Patterns taken from GDHubVirtualHIDUserClient: the Team ID check in hello, the dispatch table
// with SDK-checked argument counts, and the structure output copied through the caller's descriptor.
#include "GDHubKeys.h"
#include "GDHubKeysUserClient.h"

struct GDHubKeysUserClient_IVars {
    IOService * root;               // the provider, retained by DriverKit until Stop; not retained here
    bool authorized, protocolOK;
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

static kern_return_t sArm(OSObject * target, void * reference, IOUserClientMethodArguments * a)
{
    (void)target; (void)reference;
    uint64_t n = a->scalarInput[0];
    if (n < 1 || n > GK_MAX_BUFFERS) return kIOReturnBadArgument;
    GK_ASTORE(gGK.armBuffers, (uint32_t)n);
    GK_ASTORE(gGK.armNs, gk_timebase_ns(mach_absolute_time()));   // never clock_gettime in a driver (see gk_build_status)
    GK_ASTORE(gGK.armed, 1u);
    gk_event_add(GK_EV_ARMED, 0xFFFF, (uint32_t)n);
    GKLog("armed: the next interface Start claims (%u buffers)", (unsigned)n);
    a->scalarOutput[0] = 1;
    a->scalarOutputCount = 1;
    return kIOReturnSuccess;
}

static kern_return_t sDisarm(OSObject * target, void * reference, IOUserClientMethodArguments * a)
{
    (void)target; (void)reference; (void)a;
    GK_ASTORE(gGK.armed, 0u);
    gk_event_add(GK_EV_DISARMED, 0xFFFF, 0);
    GKLog("disarmed: the next interface Start declines");
    return kIOReturnSuccess;
}

static kern_return_t sStatus(OSObject * target, void * reference, IOUserClientMethodArguments * a)
{
    (void)target; (void)reference;
    uint8_t buf[GK_STATUS_SIZE];
    gk_build_status(buf);
    size_t n = GK_STATUS_SIZE;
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

// Positional, in selector order. Columns: function, checkCompletionExists, checkScalarInputCount, checkStructureInputSize,
// checkScalarOutputCount, checkStructureOutputSize.
static const IOUserClientMethodDispatch sMethods[GK_SEL_COUNT] = {
    /* 0 hello     */ { sHello,     0, 1, 0, 4, 0 },
    /* 1 arm       */ { sArm,       0, 1, 0, 1, 0 },
    /* 2 disarm    */ { sDisarm,    0, 0, 0, 0, 0 },
    /* 3 status    */ { sStatus,    0, 0, 0, 0, kIOUserClientVariableStructureSize },
    /* 4 terminate */ { sTerminate, 0, 0, 0, 0, 0 },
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
        if (!ivars->protocolOK) return kIOReturnUnsupported;
    }
    return super::ExternalMethod(selector, arguments, &sMethods[selector], this, nullptr);
}
