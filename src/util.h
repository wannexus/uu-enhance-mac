// uu-enhance-mac / util.h
// 日志与运行时小工具。日志写文件（/tmp/uuenhance.log 可用 UUE_LOG 覆盖），
// 因为 GUI 进程的 stdout 看不见，而且控制台日志会被系统日志淹没。
#ifndef UUE_UTIL_H
#define UUE_UTIL_H

#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>
#include <os/log.h>

#ifdef __cplusplus
extern "C" {
#endif

static char g_uue_log_path[256];
static FILE* g_uue_log_fp;

static inline const char* uue_env(const char* key, const char* fallback) {
    const char* v = getenv(key);
    return (v && *v) ? v : fallback;
}

static inline void uue_open_log(void) {
    if (g_uue_log_fp) return;
    const char* p = uue_env("UUE_LOG", "/tmp/uuenhance.log");
    snprintf(g_uue_log_path, sizeof g_uue_log_path, "%s", p);
    g_uue_log_fp = fopen(g_uue_log_path, "a");
}

static inline void uue_log(const char* fmt, ...) {
    uue_open_log();
    char line[2048];
    struct timespec ts;
    clock_gettime(CLOCK_REALTIME, &ts);
    struct tm tm;
    localtime_r(&ts.tv_sec, &tm);
    int n = snprintf(line, sizeof line, "[%02d:%02d:%02d.%03d] ",
                     tm.tm_hour, tm.tm_min, tm.tm_sec, (int)(ts.tv_nsec / 1000000));
    va_list ap;
    va_start(ap, fmt);
    vsnprintf(line + n, sizeof line - n, fmt, ap);
    va_end(ap);
    size_t len = strlen(line);
    if (g_uue_log_fp) {
        fwrite(line, 1, len, g_uue_log_fp);
        fputc('\n', g_uue_log_fp);
        fflush(g_uue_log_fp);
    }
    os_log_with_type(OS_LOG_DEFAULT, OS_LOG_TYPE_DEFAULT, "[uu-enhance] %{public}s", line + n);
}

static inline int uue_flag(const char* key) {
    const char* v = getenv(key);
    return v && *v && strcmp(v, "0") != 0;
}

#ifdef __cplusplus
}
#endif
#endif
