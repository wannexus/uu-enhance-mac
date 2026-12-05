// uu-enhance-mac / probe.c —— 会员对象探测器
//
// 会员判定在 Swift 里且没有 ObjC 方法，但对象本身在堆上：找出 isa 指向
// `UURemote.MemberPermissionCenter` 之类的实例，把 ivar 逐个读出来打日志，
// 就能看到会员档位/权益快照到底长什么样（不用解密钥、不用改代码）。
//
// UUE_MODE=probe 触发；结果追加到 /tmp/uuenhance.log（UUE_LOG 可改）。
#include "util.h"
#include "probe.h"
#include <mach/mach.h>
#include <mach/mach_vm.h>
#include <objc/runtime.h>
#include <string.h>
#include <stdio.h>
#ifndef memmem
void* memmem(const void*, size_t, const void*, size_t);
#endif

extern char* swift_demangle(const char* mangledName, size_t mangledNameLength,
                            char* outputBuffer, size_t* outputBufferSize,
                            uint32_t flags);

// Swift 类在 ObjC 运行时的名字是 mangled 的（_TtC8UURemote…），这里demangle 后比对。
static void demangle_name(const char* name, char* out, size_t outLen) {
    out[0] = 0;
    if (!name) return;
    size_t bufSize = 0;
    char* need = swift_demangle(name, strlen(name), NULL, &bufSize, 0);
    if (need) {
        snprintf(out, outLen, "%s", need);
        free(need);
        return;
    }
    snprintf(out, outLen, "%s", name);
}

static int name_is_interesting(const char* demangled) {
    static const char* keys[] = {"MemberPermissionCenter", "MemberEntitlementsRepository",
                                 "ControlMemberEntitlementSync", "MemberPrivilegeConfig",
                                 "ControlSessionVideoConfigStore", "PubUserAndDeviceData",
                                 "PubDeviceInfoData", "UserEntitlement"};
    for (size_t i = 0; i < sizeof keys / sizeof keys[0]; i++)
        if (strstr(demangled, keys[i])) return 1;
    return 0;
}

// 在可写内存里找「第一个字 == cls」的对象，数量上限 max。
static int scan_instances(Class cls, uintptr_t* out, int max) {
    int found = 0;
    mach_vm_address_t addr = 0;
    while (found < max) {
        mach_vm_size_t size = 0;
        vm_region_basic_info_data_64_t info;
        mach_msg_type_number_t count = VM_REGION_BASIC_INFO_COUNT_64;
        mach_port_t objName = MACH_PORT_NULL;
        kern_return_t kr = mach_vm_region(mach_task_self(), &addr, &size,
                                          VM_REGION_BASIC_INFO_64,
                                          (vm_region_info_t)&info, &count, &objName);
        if (kr != KERN_SUCCESS) break;
        if (info.protection & VM_PROT_WRITE) {
            uintptr_t* p = (uintptr_t*)addr;
            uintptr_t end = addr + size;
            for (; (uintptr_t)p + 8 <= end && found < max; p++) {
                if (*p == (uintptr_t)cls) out[found++] = (uintptr_t)p;
            }
        }
        addr += size;
    }
    return found;
}

static const char* readable_cstr(uintptr_t p, char* buf, size_t len) {
    if (p < 0x1000) return NULL;
    vm_size_t region_size = 0;
    vm_address_t q = (vm_address_t)p;
    vm_region_basic_info_data_64_t info;
    mach_msg_type_number_t icount = VM_REGION_BASIC_INFO_COUNT_64;
    mach_port_t oname = MACH_PORT_NULL;
    if (vm_region_64(mach_task_self(), &q, &region_size, VM_REGION_BASIC_INFO_64,
                     (vm_region_info_t)&info, &icount, &oname) != KERN_SUCCESS)
        return NULL;
    if (q > p) return NULL;
    size_t n = 0;
    const char* s = (const char*)p;
    while (n + 1 < len && s[n] && (unsigned char)s[n] >= 0x20 && (unsigned char)s[n] < 0x7f) n++;
    if (n < 3 || s[n] != 0) return NULL;
    memcpy(buf, s, n);
    buf[n] = 0;
    return buf;
}

static void dump_instance(Class cls, const char* clsName, uintptr_t obj) {
    uue_log("probe: %p isa=%s", (void*)obj, clsName);
    // 前 32 字节：isa + 若干引用
    unsigned int i = 0;
    Ivar* ivars = class_copyIvarList(cls, &i);
    for (unsigned int k = 0; k < i; k++) {
        Ivar iv = ivars[k];
        ptrdiff_t off = ivar_getOffset(iv);
        const char* nm = ivar_getName(iv);
        const char* enc = ivar_getTypeEncoding(iv);
        uintptr_t val = *(uintptr_t*)(obj + off);
        char text[128];
        const char* str = readable_cstr(val, text, sizeof text);
        uue_log("    +%-4ld %-42s %-14s = 0x%016lx  0x%016lx%s%s", (long)off, nm ? nm : "?",
                enc ? enc : "?", (unsigned long)val,
                (unsigned long)(off + 8 <= 520 ? *(uintptr_t*)(obj + off + 8) : 0),
                str ? " str=\"" : "", str ? str : "");
    }
    if (ivars) free(ivars);
    // 原始十六进制，8 字节一组，方便对照 Swift 结构体布局
    for (int row = 0; row < 512; row += 32) {
        char line[256];
        int n = snprintf(line, sizeof line, "    [%3d] ", row);
        for (int c = 0; c < 32 && n + 20 < (int)sizeof line; c += 8)
            n += snprintf(line + n, sizeof line - n, "%016lx  ", (unsigned long)*(uintptr_t*)(obj + row + c));
        uue_log("%s", line);
    }
}

void uue_probe_member(void) {
    uue_log("probe: 开始找会员对象");
    int total = 0;
    unsigned int n = 0;
    Class* all = objc_copyClassList(&n);
    for (unsigned int i = 0; i < n; i++) {
        char dn[256];
        demangle_name(class_getName(all[i]), dn, sizeof dn);
        if (!name_is_interesting(dn)) continue;
        uue_log("probe: 关注类 %s（%s）", dn, class_getName(all[i]));
        uintptr_t hits[8];
        int hn = scan_instances(all[i], hits, 8);
        uue_log("probe: %s 命中实例 %d 个", dn, hn);
        for (int k = 0; k < hn; k++) {
            dump_instance(all[i], dn, hits[k]);
            total++;
        }
    }
    if (all) free(all);
    uue_log("probe: 完成，共 dump %d 个实例", total);
}

// ---- 在可写内存里按字符串找「已解密」的权益结构，打印上下文 ----
#include <mach/mach.h>

static void dump_window(const unsigned char* p, int before, int after) {
    char line[256];
    for (int row = -before; row < after; row += 16) {
        int n = snprintf(line, sizeof line, "      %+5d | ", row);
        const unsigned char* q = p + row;
        for (int c = 0; c < 16 && n + 4 < (int)sizeof line; c++)
            n += snprintf(line + n, sizeof line - n, "%02x ", q[c]);
        n += snprintf(line + n, sizeof line - n, " | ");
        for (int c = 0; c < 16 && n + 2 < (int)sizeof line; c++)
            n += snprintf(line + n, sizeof line - n, "%c",
                          (q[c] >= 0x20 && q[c] < 0x7f) ? q[c] : '.');
        uue_log("%s", line);
    }
}

void uue_scan_plaintext(const char* needle) {
    uue_log("scan: 找 %s", needle);
    size_t nlen = strlen(needle);
    int hits = 0;
    mach_vm_address_t addr = 0;
    while (hits < 12) {
        mach_vm_size_t size = 0;
        vm_region_basic_info_data_64_t info;
        mach_msg_type_number_t count = VM_REGION_BASIC_INFO_COUNT_64;
        mach_port_t oname = MACH_PORT_NULL;
        if (mach_vm_region(mach_task_self(), &addr, &size, VM_REGION_BASIC_INFO_64,
                           (vm_region_info_t)&info, &count, &oname) != KERN_SUCCESS)
            break;
        if ((info.protection & VM_PROT_WRITE) && (info.protection & VM_PROT_READ)) {
            const unsigned char* base = (const unsigned char*)addr;
            for (size_t i = 0; i + nlen < size && hits < 12; i++) {
                if (base[i] != (unsigned char)needle[0]) continue;
                if (memcmp(base + i, needle, nlen) != 0) continue;
                if (i < 64 || i + 256 > size) continue;  // 窗口要完整落在页内附近
                // 我们的日志缓冲区里也有这些字面量，跳过（含 "scan:" 或 "uu-enhance"）
                if (memmem(base + (i > 512 ? i - 512 : 0), i > 512 ? 512 : i, "scan:", 5) ||
                    memmem(base + (i > 512 ? i - 512 : 0), i > 512 ? 512 : i, "uu-enhance", 10))
                    continue;
                uue_log("scan: 命中 #%d @ %p", hits + 1, (const void*)(base + i));
                dump_window(base + i, 64, 192);
                hits++;
                i += nlen;
            }
        }
        addr += size;
    }
    uue_log("scan: 共 %d 处", hits);
}
