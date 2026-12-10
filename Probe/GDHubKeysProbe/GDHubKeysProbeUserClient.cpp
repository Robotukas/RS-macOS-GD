// The probe's user client (throwaway). Patterns taken from GDHubVirtualHIDUserClient: the Team ID check in hello, the dispatch table
// with SDK-checked argument counts, and the structure output copied through the caller's descriptor.
#include "GDHubKeysProbe.h"
#include "GDHubKeysProbeRoot.h"
#include "GDHubKeysProbeSecond.h"
#include "GDHubKeysProbeUserClient.h"

struct GDHubKeysProbeUserClient_IVars {
    IOService * root;               // the provider, retained by DriverKit until Stop; not retained here
    uint32_t role;                  // KP_ROLE_CLAIM or KP_ROLE_SECOND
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
static bool callerIsGDHub(GDHubKeysProbeUserClient * self)
{
    OSDictionary * e = nullptr;
    if (self->CopyClientEntitlements(&e) != kIOReturnSuccess || !e) {
        KPLog("hello: caller has no entitlements");
        return false;
    }
    bool teamPresent = false, appPresent = false;
    bool teamOK = entitlementEquals(e, "com.apple.developer.team-identifier", KP_TEAM_ID, &teamPresent);
    bool appOK  = entitlementEquals(e, "com.apple.application-identifier", KP_APP_ID, &appPresent);
    bool ok = teamOK && (!appPresent || appOK);
    if (!ok) KPLog("hello: caller check failed: team present=%d ok=%d app present=%d ok=%d", (int)teamPresent, (int)teamOK, (int)appPresent, (int)appOK);
    e->release();
    return ok;
}

static kern_return_t sHello(OSObject * target, void * reference, IOUserClientMethodArguments * a)
{
    (void)reference;
    auto uc = OSRequiredCast(GDHubKeysProbeUserClient, target);
    auto iv = uc->ivars;
    if (!iv->authorized) {
        if (!callerIsGDHub(uc)) {
            KPLog("hello: refused, caller is not team %{public}s (0x%x)", KP_TEAM_ID, (unsigned)kIOReturnNotPermitted);
            return kIOReturnNotPermitted;
        }
        iv->authorized = true;
    }
    iv->protocolOK = (a->scalarInput[0] == KP_PROTOCOL_VERSION);
    a->scalarOutput[0] = KP_PROTOCOL_VERSION;
    a->scalarOutput[1] = (uint64_t)KEYS_PROBE_BUILD;
    a->scalarOutput[2] = (uint64_t)getpid();
    a->scalarOutput[3] = KP_ALOAD(gKP.nonce);
    a->scalarOutput[4] = iv->role;
    a->scalarOutputCount = 5;
    return kIOReturnSuccess;
}

static kern_return_t sArm(OSObject * target, void * reference, IOUserClientMethodArguments * a)
{
    (void)target; (void)reference;
    uint64_t n = a->scalarInput[0];
    if (n < 1 || n > KP_MAX_BUFFERS) return kIOReturnBadArgument;
    KP_ASTORE(gKP.armBuffers, (uint32_t)n);
    KP_ASTORE(gKP.armNs, clock_gettime_nsec_np(CLOCK_UPTIME_RAW));
    KP_ASTORE(gKP.armed, 1u);
    kp_event_add(KP_EV_ARMED, 0xFFFF, (uint32_t)n);
    KPLog("armed: the next interface Start claims (%u buffers)", (unsigned)n);
    a->scalarOutput[0] = 1;
    a->scalarOutputCount = 1;
    return kIOReturnSuccess;
}

static kern_return_t sDisarm(OSObject * target, void * reference, IOUserClientMethodArguments * a)
{
    (void)target; (void)reference; (void)a;
    KP_ASTORE(gKP.armed, 0u);
    kp_event_add(KP_EV_DISARMED, 0xFFFF, 0);
    KPLog("disarmed: the next interface Start declines");
    return kIOReturnSuccess;
}

static kern_return_t sStatus(OSObject * target, void * reference, IOUserClientMethodArguments * a)
{
    (void)reference;
    auto uc = OSRequiredCast(GDHubKeysProbeUserClient, target);
    uint8_t buf[KP_STATUS_SIZE];
    kp_build_status(buf, uc->ivars->role);
    size_t n = KP_STATUS_SIZE;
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

// The deliberate crash (Q15), behind a magic argument and only after hello. The owner allowed ONE crash of THE PROBE (2026-12-10 13:09);
// nothing of the real driver has such a selector. A write through a null pointer, so macOS sees an ordinary fault.
static kern_return_t sCrashOnce(OSObject * target, void * reference, IOUserClientMethodArguments * a)
{
    (void)target; (void)reference;
    if (a->scalarInput[0] != KP_CRASH_MAGIC) return kIOReturnBadArgument;
    kp_event_add(KP_EV_CRASH, 0xFFFF, 0);
    KPLog("crashOnce: the probe crashes itself now, on purpose");
    *(volatile uint32_t *)nullptr = 0xDEAD0001u;
    return kIOReturnError;       // not reached
}

// devTerminate's pattern: interface services first (a Start from now on declines), then the root, so the process can exit and a
// replacement build can start without a reboot (T0 finding: the old code keeps running otherwise).
static kern_return_t sTerminate(OSObject * target, void * reference, IOUserClientMethodArguments * a)
{
    (void)reference; (void)a;
    auto uc = OSRequiredCast(GDHubKeysProbeUserClient, target);
    kp_event_add(KP_EV_TERMINATE, 0xFFFF, 0);
    KPLog("terminate: interface services, then the root");
    kp_terminate_services();
    kern_return_t kr = uc->ivars->root ? uc->ivars->root->Terminate(0) : kIOReturnNotReady;
    KPLog("terminate: root Terminate returned 0x%x", (unsigned)kr);
    return kr;
}

// Positional, in selector order. Columns: function, checkCompletionExists, checkScalarInputCount, checkStructureInputSize,
// checkScalarOutputCount, checkStructureOutputSize.
static const IOUserClientMethodDispatch sMethods[KP_SEL_COUNT] = {
    /* 0 hello     */ { sHello,     0, 1, 0, 5, 0 },
    /* 1 arm       */ { sArm,       0, 1, 0, 1, 0 },
    /* 2 disarm    */ { sDisarm,    0, 0, 0, 0, 0 },
    /* 3 status    */ { sStatus,    0, 0, 0, 0, kIOUserClientVariableStructureSize },
    /* 4 crashOnce */ { sCrashOnce, 0, 1, 0, 0, 0 },
    /* 5 terminate */ { sTerminate, 0, 0, 0, 0, 0 },
};

bool GDHubKeysProbeUserClient::init()
{
    if (!super::init()) return false;
    ivars = IONewZero(GDHubKeysProbeUserClient_IVars, 1);
    return ivars != nullptr;
}

void GDHubKeysProbeUserClient::free()
{
    IOSafeDeleteNULL(ivars, GDHubKeysProbeUserClient_IVars, 1);
    super::free();
}

kern_return_t IMPL(GDHubKeysProbeUserClient, Start)
{
    kern_return_t kr = Start(provider, SUPERDISPATCH);
    if (kr != kIOReturnSuccess) return kr;
    ivars->root = provider;
    ivars->role = OSDynamicCast(GDHubKeysProbeRoot, provider) ? KP_ROLE_CLAIM : KP_ROLE_SECOND;
    kp_event_add(KP_EV_USER_CLIENT, 0xFFFF, 1);
    KPLog("client start role=%u", (unsigned)ivars->role);
    return kIOReturnSuccess;
}

kern_return_t IMPL(GDHubKeysProbeUserClient, Stop)
{
    kp_event_add(KP_EV_USER_CLIENT, 0xFFFF, 0);
    KPLog("client stop");
    return Stop(provider, SUPERDISPATCH);
}

kern_return_t GDHubKeysProbeUserClient::ExternalMethod(uint64_t selector, IOUserClientMethodArguments * arguments,
                                                       const IOUserClientMethodDispatch * dispatch,
                                                       OSObject * target, void * reference)
{
    (void)dispatch; (void)target; (void)reference;
    if (selector >= KP_SEL_COUNT) return kIOReturnBadArgument;
    if (selector != KP_SEL_HELLO) {
        if (!ivars->authorized) return kIOReturnNotPermitted;
        if (!ivars->protocolOK) return kIOReturnUnsupported;
    }
    return super::ExternalMethod(selector, arguments, &sMethods[selector], this, nullptr);
}
