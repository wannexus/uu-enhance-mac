#ifndef UUE_FEATURES_H
#define UUE_FEATURES_H
#ifdef __cplusplus
extern "C" {
#endif
void uue_install_features(const char* mainImage);

#ifdef __cplusplus
extern "C" {
#endif
void uue_net_start(const char* mode);
#ifdef __cplusplus
}
#endif
void uue_run_selftest(void);
#ifdef __cplusplus
}
#endif
#endif
