#ifndef UUE_HOOK_H
#define UUE_HOOK_H
#include <objc/runtime.h>
#ifdef __cplusplus
extern "C" {
#endif

// 内联挂钩：接管 target 的头几条指令，跳到 replacement。
// 成功时 *original 拿到「被搬走的原指令 + 跳回」的中转函数，可以正常调用。
int uue_hook(void* target, void* replacement, void** original);

// 只改 4 字节分支（不搬指令，用于「跳板空间够、原函数不需要回调」的场合）。
int uue_hook_branch(void* target, void* replacement);

// 直接按机器码写 4 字节（自带 icache 刷新），用于替换判定指令。
int uue_patch_u32(void* target, unsigned int expect, unsigned int word);

// Objective-C 方法交换，返回原 IMP（旧调用约定下等价于「原来的实现」）。
IMP uue_swizzle(Class cls, SEL sel, IMP newImp, int isClassMethod);

// 把一段可执行内存改成可读写（mach_vm_protect），用完记得恢复。
int uue_make_writable(void* addr, size_t len);
int uue_restore_exec(void* addr, size_t len);

void uue_log_hook_stats(void);

#ifdef __cplusplus
}
#endif
#endif
