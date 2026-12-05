// uu-enhance-mac / dylib.c —— 注入入口。
//
// 装载进 UURemote 主进程后做三件事：
//   1) UUE_DUMP=1   运行时清点可挂钩的入口（ObjC 方法 + Swift 类型），写到 /tmp/uuenhance-dump.txt
//   2) UUE_SELFTEST=1 自检：挂钩本 dylib 自己的函数，验证跳板/改码/权限都正常
//   3) 默认        按 features.c 里已定位的入口装上功能模块
#include "util.h"
#include "hook.h"
#include "inventory.h"
#include "features.h"
#include <mach-o/dyld.h>
#include <unistd.h>

__attribute__((constructor))
static void uue_bootstrap(void) {
    const char* exe = _dyld_get_image_name(0);
    uue_log("载入：pid=%d exe=%s", getpid(), exe ? exe : "?");

    if (uue_flag("UUE_DUMP")) {
        uue_dump_inventory(exe, NULL);
    }
    if (uue_flag("UUE_SELFTEST")) {
        uue_run_selftest();
    }
    uue_install_features(exe);
    uue_log_hook_stats();
}
