// uu-enhance-mac / hook.c
// arm64 内联挂钩 + 方法交换。
//
// 为什么不直接用 fishhook：它只能换「导入符号」，而这里要动的是客户端自己的
// Swift/C++ 函数，没有符号可换。所以自己搬指令、自己造跳板。
//
// 跳板里最麻烦的是 PC 相对指令：ADRP / ADR / B / BL / B.cond / CBZ / TBZ /
// LDR(字面量)。搬走以后它们的相对基准变了，必须按新地址重新编码。
#include "hook.h"
#include "util.h"
#include <mach/mach.h>
#include <mach/mach_vm.h>
#include <mach/vm_map.h>
#include <libkern/OSCacheControl.h>
#include <string.h>
#include <stdint.h>
#include <errno.h>
#include <sys/mman.h>
#include <unistd.h>

static int g_hooked, g_failed;

// 代码段（__TEXT）的 maxprot 通常只有 r-x，mach_vm_protect 加写会直接 protection
// failure。macOS 上给代码页打补丁的正解是 POSIX mprotect：先 RW 拿写权限（内核做
// COW），写完再 RX 回去，全程不出现 RWX。
static int page_set(void* addr, size_t len, int prot) {
    long page = sysconf(_SC_PAGESIZE);
    uintptr_t start = (uintptr_t)addr & ~(uintptr_t)(page - 1);
    size_t span = (uintptr_t)addr + len - start;
    if (mprotect((void*)start, span, prot) != 0) {
        uue_log("mprotect(%p, %zu, %d) 失败: %s", (void*)start, span, prot, strerror(errno));
        return -1;
    }
    return 0;
}

int uue_make_writable(void* addr, size_t len) {
    return page_set(addr, len, PROT_READ | PROT_WRITE);
}

int uue_restore_exec(void* addr, size_t len) {
    return page_set(addr, len, PROT_READ | PROT_EXEC);
}

static void* alloc_exec(size_t n) {
    void* p = NULL;
    vm_address_t hint = 0;
    kern_return_t kr = mach_vm_allocate(mach_task_self(), &hint, n, VM_FLAGS_ANYWHERE);
    if (kr != KERN_SUCCESS) return NULL;
    p = (void*)hint;
    if (mach_vm_protect(mach_task_self(), hint, n, FALSE,
                        VM_PROT_READ | VM_PROT_WRITE) != KERN_SUCCESS) {
        mach_vm_deallocate(mach_task_self(), hint, n);
        return NULL;
    }
    return p;
}

static const uint32_t kLdrX16 = 0x58000050u;  // ldr x16, #8
static const uint32_t kBrX16  = 0xD61F0200u;  // br  x16

static void write_abs_jump(uint32_t* at, void* dest) {
    at[0] = kLdrX16;
    at[1] = kBrX16;
    memcpy(&at[2], &dest, sizeof dest);
}

// PC 相对指令的搬迁。返回 1 表示已处理，0 表示「不需要处理（可直接复制）」，
// -1 表示这条搬不了。
static int relocate_one(uint32_t w, uintptr_t old_pc, uintptr_t new_pc, uint32_t* out) {
    uintptr_t target;
    if ((w & 0x1F000000u) == 0x10000000u) {                 // ADR
        int64_t imm = (((int64_t)((w >> 5) & 0x7ffff) << 2) | ((w >> 29) & 3));
        if (imm & (1 << 20)) imm -= (1 << 21);
        target = old_pc + (uintptr_t)imm;
        int64_t off = (int64_t)target - (int64_t)new_pc;
        if (off < -(1 << 20) || off >= (1 << 20)) return -1;
        uint32_t immlo = (uint32_t)(off & 3),
                 immhi = (uint32_t)((off >> 2) & 0x7ffff);
        *out = 0x10000000u | (immlo << 29) | (immhi << 5) | (w & 0x1f);
        return 1;
    }
    if ((w & 0x9F000000u) == 0x90000000u) {                 // ADRP
        int64_t imm = (((int64_t)((w >> 5) & 0x7ffff) << 2) | ((w >> 29) & 3));
        if (imm & (1 << 20)) imm -= (1 << 21);
        target = (old_pc & ~(uintptr_t)0xfff) + (uintptr_t)(imm << 12);
        int64_t page_off = ((int64_t)target - (int64_t)(new_pc & ~(uintptr_t)0xfff)) >> 12;
        if (page_off < -(1 << 20) || page_off >= (1 << 20)) return -1;
        uint32_t immlo = (uint32_t)(page_off & 3),
                 immhi = (uint32_t)((page_off >> 2) & 0x7ffff);
        *out = 0x90000000u | (immlo << 29) | (immhi << 5) | (w & 0x1f);
        return 1;
    }
    if ((w & 0x7C000000u) == 0x14000000u) {                 // B / BL
        int64_t imm = (int64_t)(w & 0x3ffffff);
        if (imm & (1 << 25)) imm -= (1 << 26);
        target = old_pc + (uintptr_t)(imm << 2);
        int64_t off = ((int64_t)target - (int64_t)new_pc) >> 2;
        if (off < -(1 << 25) || off >= (1 << 25)) return -1;
        *out = (w & 0xFC000000u) | ((uint32_t)off & 0x3ffffffu);
        return 1;
    }
    if ((w & 0xFF000010u) == 0x54000000u) {                 // B.cond
        int64_t imm = (int64_t)((w >> 5) & 0x7ffff);
        if (imm & (1 << 18)) imm -= (1 << 19);
        target = old_pc + (uintptr_t)(imm << 2);
        int64_t off = ((int64_t)target - (int64_t)new_pc) >> 2;
        if (off < -(1 << 18) || off >= (1 << 18)) return -1;
        *out = (w & 0xFF00001Fu) | (((uint32_t)off & 0x7ffffu) << 5);
        return 1;
    }
    if ((w & 0x7E000000u) == 0x34000000u) {                 // CBZ / CBNZ
        int64_t imm = (int64_t)((w >> 5) & 0x7ffff);
        if (imm & (1 << 18)) imm -= (1 << 19);
        target = old_pc + (uintptr_t)(imm << 2);
        int64_t off = ((int64_t)target - (int64_t)new_pc) >> 2;
        if (off < -(1 << 18) || off >= (1 << 18)) return -1;
        *out = (w & 0xFF00001Fu) | (((uint32_t)off & 0x7ffffu) << 5);
        return 1;
    }
    if ((w & 0x7E000000u) == 0x36000000u) {                 // TBZ / TBNZ
        int64_t imm = (int64_t)((w >> 5) & 0x3fff);
        if (imm & (1 << 13)) imm -= (1 << 14);
        target = old_pc + (uintptr_t)(imm << 2);
        int64_t off = ((int64_t)target - (int64_t)new_pc) >> 2;
        if (off < -(1 << 13) || off >= (1 << 13)) return -1;
        uint32_t lo = w & 0x7E00001Fu;
        uint32_t mid = w & 0x000F0000u;                     // bit 位置 b5
        *out = lo | mid | (((uint32_t)off & 0x3fffu) << 5);
        return 1;
    }
    if ((w & 0x3B000000u) == 0x18000000u) {                 // LDR (literal) 32/64
        int64_t imm = (int64_t)((w >> 5) & 0x7ffff);
        if (imm & (1 << 18)) imm -= (1 << 19);
        target = old_pc + (uintptr_t)(imm << 2);
        int64_t off = (int64_t)target - (int64_t)new_pc;
        if (off < 0 || (off & 3)) return -1;
        off >>= 2;
        if (off >= (1 << 18)) return -1;
        *out = (w & 0xFF00001Fu) | (((uint32_t)off & 0x7ffffu) << 5);
        return 1;
    }
    return 0;                                               // 不需要改
}

int uue_hook(void* target, void* replacement, void** original) {
#if defined(__arm64__)
    uint32_t* fn = (uint32_t*)target;
    // 搬 4 条指令（16 字节），正好放得下 LDR+BR+8 字节地址的远跳。
    enum { kMove = 4 };
    uint32_t backup[kMove];
    memcpy(backup, fn, sizeof backup);
    if (backup[0] == 0 && backup[1] == 0) {   // 全零基本说明地址无效
        uue_log("hook %p: 头指令全零，地址可疑，跳过", target);
        ++g_failed;
        return -1;
    }
    size_t tsize = 16 + 4 * 16;
    uint32_t* tramp = (uint32_t*)alloc_exec(tsize);
    if (!tramp) { ++g_failed; uue_log("hook %p: 跳板分配失败", target); return -1; }

    for (int i = 0; i < kMove; ++i) {
        uint32_t w = backup[i];
        uint32_t nw = w;
        int r = relocate_one(w, (uintptr_t)&fn[i], (uintptr_t)&tramp[i], &nw);
        if (r < 0) {
            uue_log("hook %p: 第 %d 条指令 0x%08x 是跨页跳转，搬不了", target, i, w);
            mach_vm_deallocate(mach_task_self(), (vm_address_t)tramp, tsize);
            ++g_failed;
            return -1;
        }
        tramp[i] = nw;
    }
    write_abs_jump(&tramp[kMove], (void*)((uintptr_t)fn + kMove * 4));
    sys_icache_invalidate(tramp, tsize);
    if (mach_vm_protect(mach_task_self(), (vm_address_t)tramp, tsize, FALSE,
                        VM_PROT_READ | VM_PROT_EXECUTE) != KERN_SUCCESS) {
        uue_log("hook %p: 跳板改可执行失败", target);
        ++g_failed;
        return -1;
    }

    if (uue_make_writable(fn, sizeof backup) != 0) { ++g_failed; return -1; }
    write_abs_jump(fn, replacement);
    sys_icache_invalidate(fn, sizeof backup);
    uue_restore_exec(fn, sizeof backup);
    *original = (void*)tramp;
    ++g_hooked;
    uue_log("hook %p -> %p（原指令跳板 %p）", target, replacement, (void*)tramp);
    return 0;
#else
    uue_log("hook %p: 当前架构不是 arm64，未挂钩", target);
    ++g_failed;
    return -1;
#endif
}

int uue_hook_branch(void* target, void* replacement) {
#if defined(__arm64__)
    uintptr_t pc = (uintptr_t)target, to = (uintptr_t)replacement;
    int64_t off = ((int64_t)to - (int64_t)pc) >> 2;
    if (off < -(1 << 25) || off >= (1 << 25)) {
        uue_log("hook_branch %p: 目标 %p 超出 ±128MB", target, replacement);
        ++g_failed;
        return -1;
    }
    uint32_t w = 0x14000000u | ((uint32_t)off & 0x3ffffffu);
    if (uue_make_writable(target, 4) != 0) { ++g_failed; return -1; }
    memcpy(target, &w, 4);
    sys_icache_invalidate(target, 4);
    uue_restore_exec(target, 4);
    ++g_hooked;
    return 0;
#else
    (void)target; (void)replacement; ++g_failed; return -1;
#endif
}

int uue_patch_u32(void* target, unsigned int expect, unsigned int word) {
    uint32_t cur;
    memcpy(&cur, target, 4);
    if (expect && cur != expect) {
        uue_log("patch %p: 原值 0x%08x != 期望 0x%08x，不动", target, cur, expect);
        ++g_failed;
        return -1;
    }
    if (uue_make_writable(target, 4) != 0) { ++g_failed; return -1; }
    memcpy(target, &word, 4);
    sys_icache_invalidate(target, 4);
    uue_restore_exec(target, 4);
    ++g_hooked;
    return 0;
}

IMP uue_swizzle(Class cls, SEL sel, IMP newImp, int isClassMethod) {
    Class target = isClassMethod ? object_getClass((id)cls) : cls;
    Method m = class_getInstanceMethod(target, sel);
    if (!m) {
        uue_log("swizzle %s.%s: 方法不存在", class_getName(cls), sel_getName(sel));
        ++g_failed;
        return NULL;
    }
    IMP old = method_setImplementation(m, newImp);
    ++g_hooked;
    return old;
}

void uue_log_hook_stats(void) {
    uue_log("hook 统计：成功 %d，失败 %d", g_hooked, g_failed);
}
