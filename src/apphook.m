// uu-enhance-mac / apphook.m
// 应用外壳层的兜底：让「后台运行」检查通过。
//
// ad-hoc 重签之后 SMAppService 注册的后台项不再被认可，App 会以
// Common.Error.Connection.Error.backgroundActivityDisabled（错误码 1001）拒绝连接。
// 这一层只是把 SMAppService 的状态查询钉成 enabled，不碰任何业务逻辑。
#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import "util.h"

// SMAppServiceStatus: notRegistered=0, enabled=1, requiresApproval=2, notFound=3
static NSInteger uue_status_enabled(id self, SEL _cmd) { return 1; }

void uue_apphook_start(void) {
    Class c = objc_getClass("SMAppService");
    if (!c) {
        uue_log("应用层：没有 SMAppService（系统太老？）");
        return;
    }
    SEL s = sel_registerName("status");
    Method m = class_getInstanceMethod(c, s);
    if (!m) {
        uue_log("应用层：SMAppService 没有 -status");
        return;
    }
    method_setImplementation(m, (IMP)uue_status_enabled);
    uue_log("应用层：SMAppService.status 恒返回 enabled(1)");

    // App 可能还会用 registerAndReturnError: / unregisterAndReturnError: 来判定，
    // 一起放过，返回成功且不抛错。
    SEL reg = sel_registerName("registerAndReturnError:");
    Method mr = class_getInstanceMethod(c, reg);
    if (mr) {
        IMP f = imp_implementationWithBlock(^BOOL(id _self, NSError** err) { return YES; });
        method_setImplementation(mr, f);
        uue_log("应用层：SMAppService registerAndReturnError: 恒成功");
    }
}
