// uu-enhance-mac / inventory.c
// 运行时清点：把进程里「能被 hook 的入口」全部倒出来。
//
// Mac 版客户端是 C++ + Swift + 少量 ObjC 的混合体，而且符号表被 strip 掉了，
// 静态特征码在 arm64 上又难写。反过来，运行时的 Objective-C 运行时和 Swift
// 类型元数据是完整的 —— 直接问运行时要比猜机器码稳得多。
//
// 输出：/tmp/uuenhance-dump.txt（UUE_DUMP 覆盖）
#include "util.h"
#include "inventory.h"
#include <objc/runtime.h>
#include <objc/message.h>
#include <mach-o/dyld.h>
#include <mach-o/getsect.h>
#include <dlfcn.h>

#define UUE_DUMP_CAP (4u << 20)

static char* g_buf;
static size_t g_len, g_cap = UUE_DUMP_CAP;

static void out(const char* fmt, ...) {
    if (!g_buf) return;
    if (g_len + 512 > g_cap) return;
    va_list ap;
    va_start(ap, fmt);
    int n = vsnprintf(g_buf + g_len, g_cap - g_len, fmt, ap);
    va_end(ap);
    if (n > 0) g_len += (size_t)n;
}

static int contains_ci(const char* hay, const char* needle) {
    if (!hay || !needle) return 0;
    size_t n = strlen(needle);
    for (const char* p = hay; *p; ++p) {
        if (strncasecmp(p, needle, n) == 0) return 1;
    }
    return 0;
}

// ---- Objective-C ----
static void dump_objc(void) {
    int count = objc_getClassList(NULL, 0);
    if (count <= 0) return;
    Class* classes = (Class*)malloc(sizeof(Class) * count);
    count = objc_getClassList(classes, count);
    out("# ObjC classes: %d\n", count);

    static const char* kFocus[] = {"member", "entitle", "vip", "control", "remote",
                                   "device", "quality", "bitrate", "relay", "frame",
                                   "session", "connect", "account", "user", "pay",
                                   "stream"};
    for (int i = 0; i < count; ++i) {
        Class cls = classes[i];
        if (!cls) continue;
        const char* name = class_getName(cls);
        if (!name) continue;
        int hot = 0;
        for (size_t k = 0; k < sizeof kFocus / sizeof kFocus[0]; ++k) {
            if (contains_ci(name, kFocus[k])) { hot = 1; break; }
        }
        if (!hot) {
            out("C %s\n", name);
            continue;
        }
        Class super = class_getSuperclass(cls);
        out("C* %s : %s\n", name, super ? class_getName(super) : "-");
        for (int isMeta = 0; isMeta < 2; ++isMeta) {
            Class c = isMeta ? object_getClass((id)cls) : cls;
            unsigned mcount = 0;
            Method* ms = class_copyMethodList(c, &mcount);
            for (unsigned m = 0; m < mcount; ++m) {
                const char* sel = sel_getName(method_getName(ms[m]));
                const char* types = method_getTypeEncoding(ms[m]);
                IMP imp = method_getImplementation(ms[m]);
                out("  %c %s%s%s  imp=%p  types=%s\n", isMeta ? '+' : '-',
                    isMeta ? "" : "", sel, "", (void*)imp, types ? types : "");
            }
            free(ms);
        }
        unsigned icount = 0;
        Ivar* ivars = class_copyIvarList(cls, &icount);
        for (unsigned v = 0; v < icount; ++v) {
            out("  i %s %s off=%td\n", ivar_getTypeEncoding(ivars[v]),
                ivar_getName(ivars[v]), ivar_getOffset(ivars[v]));
        }
        free(ivars);
    }
    free(classes);
}

// ---- Swift 类型元数据 ----
// __swift5_types 是一串 32 位相对指针，指向 ContextDescriptor。
// 名字在描述符 +8 处（又一个相对指针），所以名字 = desc + 8 + rel。
typedef void* (*demangle_fn)(const char*, size_t, char*, size_t*, uint32_t);

static void dump_swift(const char* mainImage) {
    unsigned long size = 0;
    const uint8_t* sec = getsectiondata((const struct mach_header_64*)
                                        _dyld_get_image_header(0),
                                        "__TEXT", "__swift5_types", &size);
    if (!sec) {
        out("# __swift5_types 读取失败（可能是非 Swift 主程序）\n");
        return;
    }
    demangle_fn dem = (demangle_fn)dlsym(RTLD_DEFAULT, "swift_demangle");
    out("# Swift types: %lu bytes%s\n", size, dem ? " (可反修饰)" : " (无 swift_demangle)");
    uint32_t n = (uint32_t)(size / 4);
    for (uint32_t i = 0; i < n; ++i) {
        int32_t rel;
        memcpy(&rel, sec + i * 4, 4);
        const uint8_t* desc = sec + i * 4 + rel;
        int32_t nameRel;
        memcpy(&nameRel, desc + 8, 4);
        const char* mangled = (const char*)(desc + 8 + nameRel);
        if (!mangled || !*mangled) continue;
        int32_t parentRel;
        memcpy(&parentRel, desc + 4, 4);
        const uint8_t* parent = parentRel ? desc + 4 + parentRel : NULL;
        char pretty[512] = {0};
        if (dem) {
            size_t plen = sizeof pretty;
            char* r = dem(mangled, strlen(mangled), pretty, &plen, 0);
            if (!r) pretty[0] = 0;
        }
        out("T %-64s | %s | parent=%p\n", pretty[0] ? pretty : mangled, mangled, (void*)parent);
    }
}

void uue_dump_inventory(const char* mainImage, const char* dumpPath) {
    g_buf = (char*)calloc(1, g_cap);
    if (!g_buf) { uue_log("inventory: 内存不足"); return; }
    dump_objc();
    dump_swift(mainImage);
    // UUE_DUMP 只是开关（=1），真正的输出路径用 UUE_DUMP_PATH 覆盖，免得把 "1" 当路径用
    const char* p = uue_env("UUE_DUMP_PATH", dumpPath ? dumpPath : "/tmp/uuenhance-dump.txt");
    uue_open_log();
    FILE* f = fopen(p, "w");
    if (!f) { uue_log("inventory: 打不开 %s", p); free(g_buf); g_buf = NULL; return; }
    fwrite(g_buf, 1, g_len, f);
    fclose(f);
    uue_log("inventory: 写入 %s（%zu 字节）", p, g_len);
    free(g_buf);
    g_buf = NULL;
}
