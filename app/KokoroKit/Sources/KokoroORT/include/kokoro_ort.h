#ifndef KOKORO_ORT_H
#define KOKORO_ORT_H
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/// 一个加载好的 Kokoro 模型（带时长输出的 ONNX 导出）。
typedef struct KokoroSession KokoroSession;

/// 加载模型。失败返回 NULL，原因写进 err。
KokoroSession *kokoro_session_create(const char *model_path, int threads, char *err, int err_len);
void kokoro_session_free(KokoroSession *session);

/// 合成一段。ids 是音素编号（两头已经补好 0），style 是 256 个数的音色向量。
/// 成功返回 0，wave（24 kHz 单声道）和 durations（每个音素占多少帧）由调用方用 kokoro_free 释放。
int kokoro_session_run(KokoroSession *session, const int64_t *ids, int n_ids, const float *style, float speed,
                       float **wave, int *n_wave, float **durations, int *n_durations, char *err, int err_len);
void kokoro_free(void *pointer);

#ifdef __cplusplus
}
#endif
#endif
