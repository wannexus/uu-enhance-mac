// uu-enhance-mac / features.c
// 功能模块（对应 Windows 版的 hooks.cpp / entitlement.cpp）。
//
// 挂钩点分两层：能按名字拿到的（ObjC 方法）走 swizzle，拿不到的（Swift/C++
// 内部函数）走特征码定位 + 内联挂钩。当前先落地「自检」与「运行时清点」，
// 具体挂钩点在拿到 dump 之后按地址/符号逐个补齐。
#include "features.h"
#include "hook.h"
#include "util.h"
#include "probe.h"
#include <pthread.h>
#include <unistd.h>
void uue_net_start(const char* mode);
void uue_apphook_start(void);
#include <stdio.h>
#include <string.h>

// ---- 自检用的靶子：内联挂钩、改码、跳板回调 ----
__attribute__((noinline)) static int selftest_add(int a, int b) {
    return a + b + 1000;
}

static int (*g_orig_add)(int, int);

__attribute__((noinline)) static int selftest_hook(int a, int b) {
    // 回调原函数（走跳板），再证明钩子确实生效
    int base = g_orig_add ? g_orig_add(a, b) : -1;
    return base * 2;
}

void uue_run_selftest(void) {
    uue_log("selftest: 开始");
    int before = selftest_add(1, 2);
    uue_log("selftest: 挂钩前 selftest_add(1,2) = %d（期望 1003）", before);

    if (uue_hook((void*)selftest_add, (void*)selftest_hook, (void**)&g_orig_add) == 0) {
        int hooked = selftest_add(1, 2);              // 走钩子：1003*2 = 2006
        int via_tramp = g_orig_add ? g_orig_add(1, 2) : -1;  // 走跳板：1003
        uue_log("selftest: 挂钩后 selftest_add(1,2) = %d（期望 2006）", hooked);
        uue_log("selftest: 经跳板原函数(1,2) = %d（期望 1003）", via_tramp);
        uue_log("selftest: 结果 %s",
                (hooked == 2006 && via_tramp == 1003) ? "PASS" : "FAIL");
    } else {
        uue_log("selftest: 挂钩失败，跳板不可用");
    }

    // 直接改码：把一个函数的收尾指令换成 ret 前的立即数（这里只验证可写性）
    unsigned int cur;
    memcpy(&cur, (void*)selftest_add, 4);
    uue_log("selftest: selftest_add 首条指令 = 0x%08x", cur);
}

// 等 App 把会员快照解出来再扫（构造期太早，prefs 还没读）
static void* scan_waiter(void* arg) {
    (void)arg;
    sleep(9);
    uue_scan_plaintext("member_type");
    uue_scan_plaintext("expired_at");
    uue_scan_plaintext("entitlement");
    uue_scan_plaintext("\"userIDHash\"");
    return NULL;
}

void uue_jsonhook_install(void);
void uue_diag_start(void);
void uue_poke_ui(void);

void uue_install_features(const char* mainImage) {
    (void)mainImage;
    if (uue_flag("UUE_DIAG")) {
        uue_diag_start();
    }
    if (uue_flag("UUE_POKE")) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(8 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ uue_poke_ui(); });
    }
    if (uue_flag("UUE_JSONHOOK")) {
        uue_jsonhook_install();
    }
    const char* mode = uue_env("UUE_MODE", "observe");
    uue_log("功能模块：模式 %s", mode);
    // 会员伪装走网络层：会员档位/权益快照是服务器下发的 JSON，Swift 判定函数
    // 被 strip 改不到，但响应体在 URLSession 解码前可以改。
    if (strcmp(mode, "scan") == 0) {
        pthread_t th;
        pthread_create(&th, NULL, scan_waiter, NULL);
        return;
    }
    if (strcmp(mode, "probe") == 0) {
        uue_probe_member();
        return;
    }
    if (!uue_flag("UUE_NO_APPHOOK")) uue_apphook_start();
    uue_net_start(mode);
}
