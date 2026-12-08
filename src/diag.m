// uu-enhance-mac / diag.m —— 定位「无法连接至服务器 / 错误码 1001」到底从哪冒出来。
//
// 只在 UUE_DIAG=1 时挂上，两部分：
//   1) NSError 构造时打点：code == 1001 或 domain 里带 uuremote/nrd/NRD 的，记 domain、
//      code、localizedDescription、userInfo 的键；
//   2) NSBundle 取本地化文案时打点：key 以 Common.Error.Connection 开头的，记 key。
// 两条合起来就能看出 1001 是自家枚举还是系统错误，以及是哪条连接路径报的。
#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import <execinfo.h>
#import <dlfcn.h>
#include "util.h"

static IMP g_orig_nserror_init;
static IMP g_orig_localized;

static id uue_nserror_init(id self, SEL _cmd, NSString* domain, NSInteger code, NSDictionary* info) {
    if (code == 1001 || [domain containsString:@"uuremote"] || [domain containsString:@"nrd"] ||
        [domain containsString:@"NRD"] || [domain containsString:@"UURemote"]) {
        NSMutableString* keys = [NSMutableString string];
        for (id k in info.allKeys) [keys appendFormat:@"%@,", k];
        uue_log("诊断：NSError domain=%s code=%ld keys=[%s] desc=%s",
                domain.UTF8String ?: "?", (long)code, keys.UTF8String,
                [[info objectForKey:NSLocalizedDescriptionKey] description].UTF8String ?: "-");
        void* frames[24];
        int n = (int)backtrace(frames, 24);
        for (int i = 2; i < n; i++) {
            Dl_info di = {0};
            if (dladdr(frames[i], &di) && di.dli_sname)
                uue_log("诊断：  ← %s", di.dli_sname);
        }
    }
    return ((id(*)(id, SEL, NSString*, NSInteger, NSDictionary*))g_orig_nserror_init)(self, _cmd, domain, code, info);
}

static NSString* uue_localized(id self, SEL _cmd, NSString* key, NSString* value, NSString* table) {
    if ([key hasPrefix:@"Common.Error.Connection"] || [key hasPrefix:@"Common.Error"])
        uue_log("诊断：文案 key=%s", key.UTF8String ?: "?");
    return ((NSString*(*)(id, SEL, NSString*, NSString*, NSString*))g_orig_localized)(self, _cmd, key, value, table);
}

void uue_diag_start(void) {
    Method m = class_getInstanceMethod([NSError class], @selector(initWithDomain:code:userInfo:));
    if (m) {
        g_orig_nserror_init = method_setImplementation(m, (IMP)uue_nserror_init);
        uue_log("诊断：NSError 打点已挂");
    }
    Method l = class_getInstanceMethod([NSBundle class], @selector(localizedStringForKey:value:table:));
    if (l) {
        g_orig_localized = method_setImplementation(l, (IMP)uue_localized);
        uue_log("诊断：文案打点已挂");
    }
}
