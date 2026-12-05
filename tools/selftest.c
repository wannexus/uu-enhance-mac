// 自检宿主：dlopen 注入 dylib，验证构造函数、挂钩引擎、跳板回调是否都正常。
// 用法：./selftest <dylib 路径>
#include <dlfcn.h>
#include <stdio.h>
#include <stdlib.h>

int main(int argc, char** argv) {
    const char* lib = argc > 1 ? argv[1] : "build/libuuenhance.dylib";
    setenv("UUE_SELFTEST", "1", 1);
    setenv("UUE_LOG", "/tmp/uuenh-selftest.log", 1);
    void* h = dlopen(lib, RTLD_NOW);
    if (!h) {
        printf("dlopen 失败: %s\n", dlerror());
        return 1;
    }
    printf("dlopen ok: %s\n", lib);
    return 0;
}
