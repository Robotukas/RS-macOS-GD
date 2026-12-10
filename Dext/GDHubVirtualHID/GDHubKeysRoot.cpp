// The keys root (see GDHubKeys.h). It only marks that it ran in this process and hands out the user client.
#include "GDHubKeys.h"
#include "GDHubKeysRoot.h"
#include "GDHubKeysUserClient.h"

kern_return_t IMPL(GDHubKeysRoot, Start)
{
    kern_return_t kr = Start(provider, SUPERDISPATCH);
    if (kr != kIOReturnSuccess) return kr;
    gk_init_once();
    uint32_t n = __atomic_add_fetch(&gGK.rootStarts, 1, __ATOMIC_RELAXED);
    gk_event_add(GK_EV_ROOT_START, 0xFFFF, 0);
    GKLog("root start (rootStarts=%u)", (unsigned)n);
    return RegisterService();
}

kern_return_t IMPL(GDHubKeysRoot, Stop)
{
    __atomic_add_fetch(&gGK.rootStops, 1, __ATOMIC_RELAXED);
    gk_event_add(GK_EV_ROOT_STOP, 0xFFFF, 0);
    GKLog("root stop");
    return Stop(provider, SUPERDISPATCH);
}

kern_return_t IMPL(GDHubKeysRoot, NewUserClient)
{
    if (type != GK_USERCLIENT_TYPE) return kIOReturnBadArgument;
    IOService * c = nullptr;
    kern_return_t kr = Create(this, "UserClientProperties", &c);
    if (kr != kIOReturnSuccess) { GKLog("NewUserClient: Create failed 0x%x", (unsigned)kr); return kr; }
    *userClient = OSDynamicCast(IOUserClient, c);
    if (!*userClient) { c->release(); return kIOReturnError; }
    return kIOReturnSuccess;
}
