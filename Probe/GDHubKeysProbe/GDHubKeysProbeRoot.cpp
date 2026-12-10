// The probe's two roots (throwaway). Both only mark that they ran in this process and hand out the user client.
#include "GDHubKeysProbe.h"
#include "GDHubKeysProbeRoot.h"
#include "GDHubKeysProbeSecond.h"
#include "GDHubKeysProbeUserClient.h"

static kern_return_t rootStart(IOService * self, uint32_t role)
{
    kp_init_once();
    uint32_t n = __atomic_add_fetch(&gKP.rootStarts, 1, __ATOMIC_RELAXED);
    kp_event_add(KP_EV_ROOT_START, 0xFFFF, role);
    KPLog("root start role=%u (rootStarts=%u)", (unsigned)role, (unsigned)n);
    return self->RegisterService();
}

static void rootStop(uint32_t role)
{
    __atomic_add_fetch(&gKP.rootStops, 1, __ATOMIC_RELAXED);
    kp_event_add(KP_EV_ROOT_STOP, 0xFFFF, role);
    KPLog("root stop role=%u", (unsigned)role);
}

static kern_return_t newUserClient(IOService * self, uint32_t type, IOUserClient ** userClient)
{
    if (type != KP_USERCLIENT_TYPE) return kIOReturnBadArgument;
    IOService * c = nullptr;
    kern_return_t kr = self->Create(self, "UserClientProperties", &c);
    if (kr != kIOReturnSuccess) { KPLog("NewUserClient: Create failed 0x%x", (unsigned)kr); return kr; }
    *userClient = OSDynamicCast(IOUserClient, c);
    if (!*userClient) { c->release(); return kIOReturnError; }
    return kIOReturnSuccess;
}

kern_return_t IMPL(GDHubKeysProbeRoot, Start)
{
    kern_return_t kr = Start(provider, SUPERDISPATCH);
    if (kr != kIOReturnSuccess) return kr;
    return rootStart(this, KP_ROLE_CLAIM);
}

kern_return_t IMPL(GDHubKeysProbeRoot, Stop)
{
    rootStop(KP_ROLE_CLAIM);
    return Stop(provider, SUPERDISPATCH);
}

kern_return_t IMPL(GDHubKeysProbeRoot, NewUserClient) { return newUserClient(this, type, userClient); }

kern_return_t IMPL(GDHubKeysProbeSecond, Start)
{
    kern_return_t kr = Start(provider, SUPERDISPATCH);
    if (kr != kIOReturnSuccess) return kr;
    return rootStart(this, KP_ROLE_SECOND);
}

kern_return_t IMPL(GDHubKeysProbeSecond, Stop)
{
    rootStop(KP_ROLE_SECOND);
    return Stop(provider, SUPERDISPATCH);
}

kern_return_t IMPL(GDHubKeysProbeSecond, NewUserClient) { return newUserClient(this, type, userClient); }
