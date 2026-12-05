// 观察层：记录 App 自己序列化/解析的会员相关 JSON，以及 UserDefaults 写入的键
#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import "hook.h"
#import "util.h"

static IMP g_serImp, g_parseImp, g_setImp;

static NSString *uue_json_preview(id obj) {
    @try {
        NSData *d = [NSJSONSerialization dataWithJSONObject:obj options:0 error:nil];
        if (!d) return nil;
        NSString *s = [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding];
        return s.length > 6000 ? [s substringToIndex:6000] : s;
    } @catch (__unused NSException *e) { return nil; }
}

static id uue_ser(id self, SEL _cmd, id obj, NSJSONWritingOptions opt, NSError **err) {
    NSString *s = uue_json_preview(obj);
    if (s && ([s containsString:@"\"features\""] || [s containsString:@"member"])) {
        uue_log("序列化 %s: %s", class_getName([self class]), s.UTF8String);
    }
    return ((id (*)(id, SEL, id, NSJSONWritingOptions, NSError **))g_serImp)(self, _cmd, obj, opt, err);
}

static id uue_parse(id self, SEL _cmd, NSData *data, NSJSONReadingOptions opt, NSError **err) {
    id r = ((id (*)(id, SEL, NSData *, NSJSONReadingOptions, NSError **))g_parseImp)(self, _cmd, data, opt, err);
    @try {
        NSString *s = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
        if (s && ([s containsString:@"member_type"] || [s containsString:@"\"features\""]))
            uue_log("解析 %luB: %s", (unsigned long)data.length,
                    (s.length > 3000 ? [s substringToIndex:3000] : s).UTF8String);
    } @catch (__unused NSException *e) {}
    return r;
}

static void uue_set(id self, SEL _cmd, id value, NSString *key) {
    if ([key containsString:@"member"] || [key containsString:@"permission"] || [key containsString:@"gate"])
        uue_log("UD 写 %s <= %s (%s)", key.UTF8String,
                value ? [[value description] substringToIndex:MIN((NSUInteger)120, [[value description] length])].UTF8String : "nil",
                value ? class_getName([value class]) : "nil");
    ((void (*)(id, SEL, id, NSString *))g_setImp)(self, _cmd, value, key);
}

void uue_jsonhook_install(void) {
    Class c = objc_getClass("NSJSONSerialization");
    Method m1 = class_getClassMethod(c, @selector(dataWithJSONObject:options:error:));
    Method m2 = class_getClassMethod(c, @selector(JSONObjectWithData:options:error:));
    if (m1) { g_serImp = method_setImplementation(m1, (IMP)uue_ser); uue_log("已挂 NSJSONSerialization 序列化"); }
    if (m2) { g_parseImp = method_setImplementation(m2, (IMP)uue_parse); uue_log("已挂 NSJSONSerialization 解析"); }
    Class ud = objc_getClass("NSUserDefaults");
    Method m3 = class_getInstanceMethod(ud, @selector(setObject:forKey:));
    if (m3) { g_setImp = method_setImplementation(m3, (IMP)uue_set); uue_log("已挂 NSUserDefaults 写入"); }
}
