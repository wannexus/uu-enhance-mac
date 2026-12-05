#ifndef UUE_PROBE_H
#define UUE_PROBE_H
#ifdef __cplusplus
extern "C" {
#endif
// 从堆上找出会员相关 Swift 对象，逐个打印 ivar 与原始字节。
void uue_probe_member(void);
void uue_scan_plaintext(const char* needle);
#ifdef __cplusplus
}
#endif
#endif
