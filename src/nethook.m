// uu-enhance-mac / nethook.m —— 会员伪装（网络层）
//
// 思路：Mac 版的会员档位与权益快照是服务器下发、客户端本地缓存的。判定函数在
// Swift 里且被 strip，改不到；但下行是 JSON 过 URLSession（Alamofire 也走它），
// 注册一个 NSURLProtocol 就能在解码之前拿到明文响应体。
//
//   UUE_NET=log    只记录（/tmp/uuenhance-net.log），用来摸清接口和字段
//   UUE_NET=patch  记录 + 改写会员相关接口的响应体（免费账号当全球会员）
//
// 改写规则只作用在 URL 命中会员/权益/账号的响应上，其它接口原样放行。
#import <Foundation/Foundation.h>
#include <stdatomic.h>
#include "util.h"
#include "hook.h"
#import <objc/runtime.h>
#include <dlfcn.h>
#include <pthread.h>

static BOOL g_net_log = YES;
static BOOL g_net_patch = NO;
static pthread_mutex_t g_net_lock = PTHREAD_MUTEX_INITIALIZER;
static FILE* g_net_fp = NULL;

static NSString* const kUUENetHandled = @"uue_net_handled";

// 远未来：4102444800 = 2100-01-01（秒），4102444800000 = 毫秒版
static const double kFarFutureSec = 4102444800.0;

static void net_body_log(const char* tag, NSString* url, NSString* extra, NSData* body) {
    pthread_mutex_lock(&g_net_lock);
    if (!g_net_fp) {
        const char* p = uue_env("UUE_NET_LOG", "/tmp/uuenhance-net.log");
        g_net_fp = fopen(p, "a");
    }
    if (g_net_fp) {
        fprintf(g_net_fp, "=== [%s] %s\n", tag, url.UTF8String ?: "?");
        if (extra) fprintf(g_net_fp, "    %s\n", extra.UTF8String);
        if (body.length) {
            NSUInteger cap = body.length > 65536 ? 65536 : body.length;
            NSString* s = [[NSString alloc] initWithBytes:body.bytes
                                                  length:cap
                                                encoding:NSUTF8StringEncoding];
            if (!s) s = [[NSString alloc] initWithData:[body subdataWithRange:NSMakeRange(0, cap)]
                                              encoding:NSISOLatin1StringEncoding];
            fprintf(g_net_fp, "%s\n", s.UTF8String ?: "<binary>");
            if (body.length > cap) fprintf(g_net_fp, "… (截断，共 %lu 字节)\n", (unsigned long)body.length);
        }
        fflush(g_net_fp);
    }
    pthread_mutex_unlock(&g_net_lock);
}

static BOOL url_is_member_api(NSString* url) {
    if (!url.length) return NO;
    NSString* lower = url.lowercaseString;
    static const char* keys[] = {"member", "entitle", "privilege", "vip", "userinfo",
                                 "user_info", "account", "permission", "benefit"};
    for (size_t i = 0; i < sizeof keys / sizeof keys[0]; i++) {
        if ([lower rangeOfString:[NSString stringWithUTF8String:keys[i]]].location != NSNotFound)
            return YES;
    }
    return NO;
}

static BOOL key_is_memberish(NSString* key) {
    NSString* k = key.lowercaseString;
    static const char* keys[] = {"member", "vip", "entitle", "privilege", "benefit", "permission"};
    for (size_t i = 0; i < sizeof keys / sizeof keys[0]; i++) {
        if ([k rangeOfString:[NSString stringWithUTF8String:keys[i]]].location != NSNotFound)
            return YES;
    }
    return NO;
}

static BOOL key_is_time(NSString* key) {
    NSString* k = key.lowercaseString;
    return [k hasSuffix:@"_at"] || [k containsString:@"expire"] || [k containsString:@"expired"] ||
           [k containsString:@"end_time"] || [k containsString:@"endtime"] || [k hasSuffix:@"until"];
}

static BOOL key_is_flag(NSString* key) {
    NSString* k = key.lowercaseString;
    return [k containsString:@"is_"] || [k hasPrefix:@"is"] || [k containsString:@"enabled"] ||
           [k containsString:@"allowed"] || [k containsString:@"valid"] || [k containsString:@"has_value"];
}

// 把会员值改成「全球会员·2099 年到期·权益全开」
static id fix_value(NSString* key, id v) {
    if ([v isKindOfClass:NSNumber.class]) {
        BOOL isBool = (strcmp([v objCType], @encode(BOOL)) == 0) ||
                      (strcmp([v objCType], "c") == 0 && ([v intValue] == 0 || [v intValue] == 1));
        BOOL memberish = key_is_memberish(key);
        if (isBool) {
            if (key_is_flag(key) || memberish) return @YES;
            return v;
        }
        double d = [v doubleValue];
        if (memberish && ([key.lowercaseString containsString:@"type"] ||
                          [key.lowercaseString containsString:@"level"]))
            return @2;
        if (memberish && ([key.lowercaseString containsString:@"status"] ||
                          [key.lowercaseString containsString:@"state"]))
            return @1;
        if ((memberish || key_is_time(key)) && key_is_time(key))
            return d > 1e11 ? @(kFarFutureSec * 1000.0) : @(kFarFutureSec);
        if (memberish) return @((long long)d < 0 ? 0 : (long long)d);
        return v;
    }
    if ([v isKindOfClass:NSString.class]) {
        if (key_is_memberish(key) && [key.lowercaseString containsString:@"type"]) return @"2";
        return v;
    }
    return v;
}

static id fix_object(id o);

static id fix_dict(NSDictionary* d) {
    NSMutableDictionary* out = [NSMutableDictionary dictionaryWithCapacity:d.count];
    for (NSString* k in d) {
        out[k] = fix_value(k, fix_object(d[k]));
    }
    // 常见组合：member_type / member_status / member_expired_at 一起给
    BOOL hasMember = NO;
    for (NSString* k in out) {
        if (key_is_memberish(k)) { hasMember = YES; break; }
    }
    if (hasMember) {
        for (NSString* k in out) {
            NSString* lower = k.lowercaseString;
            if ([lower containsString:@"expired"] || [lower containsString:@"expire_at"] ||
                ([lower containsString:@"member"] && [lower hasSuffix:@"_at"])) {
                id v = out[k];
                BOOL ms = [v isKindOfClass:NSNumber.class] && [v doubleValue] > 1e11;
                out[k] = ms ? @(kFarFutureSec * 1000.0) : @(kFarFutureSec);
            }
        }
    }
    return out;
}

static id fix_object(id o) {
    if ([o isKindOfClass:NSDictionary.class]) return fix_dict(o);
    if ([o isKindOfClass:NSArray.class]) {
        NSMutableArray* arr = [NSMutableArray arrayWithCapacity:[o count]];
        for (id item in o) [arr addObject:fix_object(item)];
        return arr;
    }
    return o;
}

// 权益项数组：每项把 max/limit 拉高、allowed/has_value 置真、block_reason 清零
static id fix_entitlements(id root) {
    if (![root isKindOfClass:NSDictionary.class]) return root;
    NSMutableDictionary* d = [root mutableCopy];
    for (NSString* k in root) {
        NSString* lower = k.lowercaseString;
        if (!([lower containsString:@"entitle"] || [lower containsString:@"privilege"] ||
              [lower containsString:@"feature"] || [lower containsString:@"permission"] ||
              [lower containsString:@"benefit"]))
            continue;
        id v = root[k];
        if (![v isKindOfClass:NSArray.class]) continue;
        NSMutableArray* arr = [NSMutableArray arrayWithCapacity:[v count]];
        for (id item in v) {
            if ([item isKindOfClass:NSDictionary.class]) {
                NSMutableDictionary* e = [item mutableCopy];
                for (NSString* ek in item) {
                    NSString* el = ek.lowercaseString;
                    id ev = item[ek];
                    if ([el isEqualToString:@"max"] || [el containsString:@"limit"] ||
                        [el hasSuffix:@"_max"])
                        e[ek] = @999999;
                    else if ([el containsString:@"allowed"] || [el containsString:@"has_value"] ||
                             [el containsString:@"enabled"])
                        e[ek] = @YES;
                    else if ([el containsString:@"block_reason"] || [el containsString:@"reason"])
                        e[ek] = @0;
                    else
                        e[ek] = ev;
                }
                [arr addObject:e];
            } else {
                [arr addObject:item];
            }
        }
        d[k] = arr;
    }
    return d;
}

static NSData* rewrite_body(NSData* body, NSString* url) {
    if (!body.length || !url_is_member_api(url)) return body;
    id json = [NSJSONSerialization JSONObjectWithData:body options:0 error:NULL];
    if (!json) return body;
    id fixed = fix_entitlements(fix_object(json));
    NSData* out = [NSJSONSerialization dataWithJSONObject:fixed options:0 error:NULL];
    if (!out) return body;
    net_body_log("改写后", url, nil, out);
    return out;
}

// ---- NSURLProtocol 子类：接管 http(s)，在解码前记录/改写响应体 ----
@interface UUENetProtocol : NSURLProtocol
@end

@implementation UUENetProtocol

static _Atomic int g_net_seen = 0;

+ (BOOL)canInitWithRequest:(NSURLRequest*)request {
    NSString* s = request.URL.absoluteString;
    if (g_net_log && atomic_load(&g_net_seen) < 40) {
        atomic_fetch_add(&g_net_seen, 1);
        uue_log("网络层：看到请求 %s %s", (request.HTTPMethod ?: @"?").UTF8String, s.UTF8String);
    }
    if (!s) return NO;
    if (!([s hasPrefix:@"http://"] || [s hasPrefix:@"https://"])) return NO;
    if ([NSURLProtocol propertyForKey:kUUENetHandled inRequest:request]) return NO;
    return YES;
}

+ (NSURLRequest*)canonicalRequestForRequest:(NSURLRequest*)request { return request; }

+ (BOOL)requestIsCacheEquivalent:(NSURLRequest*)a toRequest:(NSURLRequest*)b { return NO; }

- (void)startLoading {
    NSMutableURLRequest* req = [self.request mutableCopy];
    [NSURLProtocol setProperty:@YES forKey:kUUENetHandled inRequest:req];
    if (g_net_log) {
        NSString* bodyText = nil;
        if (req.HTTPBody.length) {
            bodyText = [[NSString alloc] initWithData:req.HTTPBody encoding:NSUTF8StringEncoding];
            if (!bodyText)
                bodyText = [[NSString alloc] initWithData:req.HTTPBody encoding:NSISOLatin1StringEncoding];
            if (bodyText.length > 4000) bodyText = [bodyText substringToIndex:4000];
        }
        net_body_log((req.HTTPMethod ?: @"?").UTF8String, req.URL.absoluteString, bodyText, nil);
    }
    NSURLSessionDataTask* task = [[NSURLSession sharedSession]
        dataTaskWithRequest:req
          completionHandler:^(NSData* data, NSURLResponse* resp, NSError* err) {
            if (err) {
                [self.client URLProtocol:self didFailWithError:err];
                return;
            }
            NSData* body = data;
            if (g_net_patch && data.length) body = rewrite_body(data, req.URL.absoluteString);
            if (g_net_log && data.length)
                net_body_log("响应", req.URL.absoluteString,
                             [NSString stringWithFormat:@"HTTP %ld %lu 字节",
                                                        (long)[(NSHTTPURLResponse*)resp statusCode],
                                                        (unsigned long)data.length],
                             data);
            [self.client URLProtocol:self
                  didReceiveResponse:resp
                  cacheStoragePolicy:NSURLCacheStorageNotAllowed];
            if (body.length) [self.client URLProtocol:self didLoadData:body];
            [self.client URLProtocolDidFinishLoading:self];
          }];
    [task resume];
}

- (void)stopLoading {
}

@end

// 有些 App 用自己构造的 NSURLSessionConfiguration，registerClass 的全局表不一定被带上，
// 所以再把 session 构造点包一层：把我们的 protocol 塞进它的 protocolClasses。
static id (*g_orig_sessionWithConfig)(id, SEL, id, id, id);

static id uue_sessionWithConfig(id self, SEL _cmd, id config, id delegate, id queue) {
    @try {
        if ([config isKindOfClass:NSURLSessionConfiguration.class]) {
            NSMutableArray* classes = [NSMutableArray arrayWithArray:
                                       [(NSURLSessionConfiguration*)config protocolClasses] ?: @[]];
            BOOL has = NO;
            for (id c in classes) if (c == [UUENetProtocol class]) { has = YES; break; }
            if (!has) [classes addObject:[UUENetProtocol class]];
            [(NSURLSessionConfiguration*)config setProtocolClasses:classes];
            uue_log("网络层：session 构造，protocolClasses=%lu", (unsigned long)classes.count);
        }
    } @catch (NSException* e) {
        uue_log("网络层：注入 protocol 失败 %s", e.reason.UTF8String);
    }
    return g_orig_sessionWithConfig(self, _cmd, config, delegate, queue);
}

static void install_session_swizzle(void) {
    Class cls = NSClassFromString(@"NSURLSession");
    SEL sel = NSSelectorFromString(@"sessionWithConfiguration:delegate:delegateQueue:");
    Method m = cls ? class_getClassMethod(cls, sel) : NULL;
    if (!m) { uue_log("网络层：找不到 sessionWithConfiguration:"); return; }
    g_orig_sessionWithConfig = (void*)method_getImplementation(m);
    uue_swizzle(cls, sel, (IMP)uue_sessionWithConfig, 1);
    uue_log("网络层：NSURLSession 构造已挂钩");
}

// ---- CFNetwork 的 C 层：App 里没有 URLSession 请求时，多半走 CFReadStream ----
// 这里只做探针：把流里读到的明文抓一份，确认 HTTP 客户端到底在哪一层。
typedef CFIndex (*cf_read_fn)(CFReadStreamRef, UInt8*, CFIndex);
static cf_read_fn g_orig_cfread;

static CFIndex uue_cfread(CFReadStreamRef stream, UInt8* buf, CFIndex len) {
    CFIndex n = g_orig_cfread ? g_orig_cfread(stream, buf, len) : -1;
    if (n > 0) {
        CFIndex cap = n > 512 ? 512 : n;
        CFStringRef s = CFStringCreateWithBytes(kCFAllocatorDefault, buf, cap, kCFStringEncodingUTF8, false);
        if (s) {
            char tmp[1024];
            if (CFStringGetCString(s, tmp, sizeof tmp, kCFStringEncodingUTF8))
                net_body_log("CFReadStream", @"", [NSString stringWithUTF8String:tmp], nil);
            CFRelease(s);
        }
    }
    return n;
}

static void install_cf_probe(void) {
    void* p = dlsym(RTLD_DEFAULT, "CFReadStreamRead");
    if (!p) { uue_log("网络层：找不到 CFReadStreamRead"); return; }
    if (uue_hook(p, (void*)uue_cfread, (void**)&g_orig_cfread) == 0)
        uue_log("网络层：CFReadStreamRead 已挂钩（探针）");
    else
        uue_log("网络层：CFReadStreamRead 挂钩失败");
}

void uue_net_start(const char* mode) {
    (void)mode;
    const char* net = uue_env("UUE_NET", NULL);
    // 默认关闭：往 App 的 NSURLSessionConfiguration 里塞自定义 NSURLProtocol 会把
    // URLSessionWebSocketTask 弄坏 —— 信令通道 wss://sig-*.nrd.nie.163.com 连不上，
    // 主界面就一直挂「无法连接至服务器 错误码：1001，请检查网络配置」，切画质这类
    // 走信令的操作也会报错。会员伪装的主路径是 tools/mitm/mitm.py（回包改写），
    // 这一层只作 UUE_NET=log / patch 时的手动排查工具。
    if (!net) {
        uue_log("网络层：默认关闭（会员伪装走 MITM；需要抓包再设 UUE_NET=log）");
        return;
    }
    if (strcmp(net, "off") == 0) {
        uue_log("网络层：关闭");
        return;
    }
    g_net_patch = (strcmp(net, "patch") == 0);
    if (strcmp(net, "probe-cf") == 0) install_cf_probe();
    g_net_log = YES;
    [NSURLProtocol registerClass:[UUENetProtocol class]];
    install_session_swizzle();
    uue_log("网络层：NSURLProtocol 已注册，模式 %s（日志 %s）", net,
            uue_env("UUE_NET_LOG", "/tmp/uuenhance-net.log"));
}
