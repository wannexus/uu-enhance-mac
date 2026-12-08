// uu-enhance-mac / apphook.m
// 应用外壳层的兜底：让「后台运行」检查通过。
//
// ad-hoc 重签之后 SMAppService 注册的后台项不再被认可，App 会以
// Common.Error.Connection.Error.backgroundActivityDisabled（错误码 1001）拒绝连接。
// 这一层只把 SMAppService 的状态查询钉成 enabled，不碰任何业务逻辑。
//
// 关键点（macOS 26/27 实测）：
// 1) `+[SMAppService mainAppService]` 返回的不是 SMAppService 本体，而是私有子类
//    `MainAppService`，且子类自己覆盖了 -status。只 hook 父类时子类照样返回
//    3(notFound) → 仍然 1001。
// 2) 这个子类是 ServiceManagement 框架加载后才注册的，constructor 里
//    objc_getClassList 还看不到它。所以改成「拿到实例后再补钩」：把
//    mainAppService / agentServiceWithPlistName: / daemonServiceWithPlistName: /
//    loginItemServiceWithIdentifier: 这几个工厂方法包一层，返回前把它实际
//    类的 -status 等钉掉。
#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import "util.h"

// SMAppServiceStatus: notRegistered=0, enabled=1, requiresApproval=2, notFound=3
static NSInteger uue_status_enabled(id self, SEL _cmd) { return 1; }
static BOOL uue_bool_true(id self, SEL _cmd, NSError** err) { return YES; }
static BOOL uue_legacy_enabled(id self, SEL _cmd, id url) { return YES; }

static void uue_patch_class(Class c) {
    if (!c) return;
    const char* name = class_getName(c);

    SEL s = sel_registerName("status");
    Method m = class_getInstanceMethod(c, s);
    if (m) {
        method_setImplementation(m, (IMP)uue_status_enabled);
        uue_log("应用层：%s -status 恒返回 enabled(1)", name);
    }
    const char* sels[] = {"registerAndReturnError:", "unregisterAndReturnError:"};
    for (int i = 0; i < 2; i++) {
        SEL sel = sel_registerName(sels[i]);
        Method mr = class_getInstanceMethod(c, sel);
        if (mr) {
            method_setImplementation(mr, (IMP)uue_bool_true);
            uue_log("应用层：%s -%s 恒成功", name, sels[i]);
        }
    }
}

// 工厂方法的替换：先调原实现拿实例，再把它自己的类补钩。
typedef id (*id_fn)(id, SEL);
typedef id (*id_arg_fn)(id, SEL, id);

#define UUE_WRAP(cls, selname) \
    static IMP g_orig_##cls##_##selname; \
    static id uue_##cls##_##selname(id self, SEL _cmd) { \
        id obj = ((id_fn)g_orig_##cls##_##selname)(self, _cmd); \
        if (obj) uue_patch_class(object_getClass(obj)); \
        return obj; \
    }

static IMP g_orig_mainAppService;
static id uue_mainAppService(id self, SEL _cmd) {
    id obj = ((id_fn)g_orig_mainAppService)(self, _cmd);
    if (obj) uue_patch_class(object_getClass(obj));
    return obj;
}

static IMP g_orig_agent, g_orig_daemon, g_orig_login;
static id uue_agentService(id self, SEL _cmd, id arg) {
    id obj = ((id_arg_fn)g_orig_agent)(self, _cmd, arg);
    if (obj) uue_patch_class(object_getClass(obj));
    return obj;
}
static id uue_daemonService(id self, SEL _cmd, id arg) {
    id obj = ((id_arg_fn)g_orig_daemon)(self, _cmd, arg);
    if (obj) uue_patch_class(object_getClass(obj));
    return obj;
}
static id uue_loginItemService(id self, SEL _cmd, id arg) {
    id obj = ((id_arg_fn)g_orig_login)(self, _cmd, arg);
    if (obj) uue_patch_class(object_getClass(obj));
    return obj;
}

static void uue_hook_factory(Class root, const char* selname, IMP repl, IMP* orig) {
    SEL sel = sel_registerName(selname);
    Method m = class_getClassMethod(root, sel);
    if (!m) {
        uue_log("应用层：SMAppService 没有 +%s", selname);
        return;
    }
    *orig = method_getImplementation(m);
    method_setImplementation(m, repl);
    uue_log("应用层：+%s 已接管（返回前补钩实例类）", selname);
}

void uue_apphook_start(void) {
    Class root = objc_getClass("SMAppService");
    if (!root) {
        uue_log("应用层：没有 SMAppService（系统太老？）");
        return;
    }

    Method legacy = class_getClassMethod(root, sel_registerName("statusForLegacyURL:"));
    if (legacy) {
        method_setImplementation(legacy, (IMP)uue_legacy_enabled);
        uue_log("应用层：SMAppService +statusForLegacyURL: 恒返回 enabled");
    }

    uue_hook_factory(root, "mainAppService", (IMP)uue_mainAppService, &g_orig_mainAppService);
    uue_hook_factory(root, "agentServiceWithPlistName:", (IMP)uue_agentService, &g_orig_agent);
    uue_hook_factory(root, "daemonServiceWithPlistName:", (IMP)uue_daemonService, &g_orig_daemon);
    uue_hook_factory(root, "loginItemServiceWithIdentifier:", (IMP)uue_loginItemService, &g_orig_login);

    // 基类也钉一遍，顺带把已经注册出来的子类扫一遍（能扫到就省一次调用）。
    uue_patch_class(root);
    int n = objc_getClassList(NULL, 0);
    Class* list = (Class*)malloc(sizeof(Class) * (size_t)n);
    n = objc_getClassList(list, n);
    int patched = 1;
    for (int i = 0; i < n; i++) {
        Class c = list[i];
        if (c == root) continue;
        for (Class k = class_getSuperclass(c); k; k = class_getSuperclass(k)) {
            if (k == root) { uue_patch_class(c); patched++; break; }
        }
    }
    free(list);
    uue_log("应用层：SMAppService 家族共处理 %d 个类", patched);
}
