#include "kokoro_ort.h"
#include <onnxruntime/onnxruntime_c_api.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

struct KokoroSession {
    const OrtApi *api;
    OrtEnv *env;
    OrtSession *session;
    OrtMemoryInfo *memory;
};

static int fail(const OrtApi *api, OrtStatus *status, char *err, int err_len) {
    if (status == NULL) return 0;
    if (err != NULL && err_len > 0) snprintf(err, (size_t)err_len, "%s", api->GetErrorMessage(status));
    api->ReleaseStatus(status);
    return 1;
}

KokoroSession *kokoro_session_create(const char *model_path, int threads, char *err, int err_len) {
    const OrtApi *api = OrtGetApiBase()->GetApi(ORT_API_VERSION);
    if (api == NULL) {
        if (err != NULL && err_len > 0) snprintf(err, (size_t)err_len, "onnxruntime api version mismatch");
        return NULL;
    }
    KokoroSession *s = calloc(1, sizeof(KokoroSession));
    if (s == NULL) return NULL;
    s->api = api;
    OrtSessionOptions *options = NULL;
    if (fail(api, api->CreateEnv(ORT_LOGGING_LEVEL_ERROR, "kokoro", &s->env), err, err_len)) goto bad;
    // 这个库里编进了向微软上报使用情况的代码，头文件说默认是开的。朗读不需要联网，明确关掉。
    if (fail(api, api->DisableTelemetryEvents(s->env), err, err_len)) goto bad;
    if (fail(api, api->CreateSessionOptions(&options), err, err_len)) goto bad;
    if (threads > 0 && fail(api, api->SetIntraOpNumThreads(options, threads), err, err_len)) goto bad;
    if (fail(api, api->SetSessionGraphOptimizationLevel(options, ORT_ENABLE_ALL), err, err_len)) goto bad;
    if (fail(api, api->CreateSession(s->env, model_path, options, &s->session), err, err_len)) goto bad;
    if (fail(api, api->CreateCpuMemoryInfo(OrtArenaAllocator, OrtMemTypeDefault, &s->memory), err, err_len)) goto bad;
    api->ReleaseSessionOptions(options);
    return s;
bad:
    if (options != NULL) api->ReleaseSessionOptions(options);
    kokoro_session_free(s);
    return NULL;
}

void kokoro_session_free(KokoroSession *s) {
    if (s == NULL) return;
    if (s->memory != NULL) s->api->ReleaseMemoryInfo(s->memory);
    if (s->session != NULL) s->api->ReleaseSession(s->session);
    if (s->env != NULL) s->api->ReleaseEnv(s->env);
    free(s);
}

static int copy_floats(const OrtApi *api, OrtValue *value, float **out, int *count, char *err, int err_len) {
    OrtTensorTypeAndShapeInfo *info = NULL;
    size_t n = 0;
    float *data = NULL;
    if (fail(api, api->GetTensorTypeAndShape(value, &info), err, err_len)) return 1;
    OrtStatus *status = api->GetTensorShapeElementCount(info, &n);
    api->ReleaseTensorTypeAndShapeInfo(info);
    if (fail(api, status, err, err_len)) return 1;
    if (fail(api, api->GetTensorMutableData(value, (void **)&data), err, err_len)) return 1;
    float *copy = malloc(sizeof(float) * (n > 0 ? n : 1));
    if (copy == NULL) return 1;
    memcpy(copy, data, sizeof(float) * n);
    *out = copy;
    *count = (int)n;
    return 0;
}

int kokoro_session_run(KokoroSession *s, const int64_t *ids, int n_ids, const float *style, float speed,
                       float **wave, int *n_wave, float **durations, int *n_durations, char *err, int err_len) {
    const OrtApi *api = s->api;
    OrtValue *inputs[3] = {NULL, NULL, NULL};
    OrtValue *outputs[2] = {NULL, NULL};
    const char *input_names[3] = {"input_ids", "style", "speed"};
    const char *output_names[2] = {"waveform", "durations"};
    int64_t ids_shape[2] = {1, n_ids};
    int64_t style_shape[2] = {1, 256};
    int64_t speed_shape[1] = {1};
    int result = 1;
    *wave = NULL;
    *durations = NULL;

    if (fail(api, api->CreateTensorWithDataAsOrtValue(s->memory, (void *)ids, sizeof(int64_t) * (size_t)n_ids, ids_shape, 2,
                                                       ONNX_TENSOR_ELEMENT_DATA_TYPE_INT64, &inputs[0]), err, err_len)) goto done;
    if (fail(api, api->CreateTensorWithDataAsOrtValue(s->memory, (void *)style, sizeof(float) * 256, style_shape, 2,
                                                       ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT, &inputs[1]), err, err_len)) goto done;
    if (fail(api, api->CreateTensorWithDataAsOrtValue(s->memory, &speed, sizeof(float), speed_shape, 1,
                                                       ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT, &inputs[2]), err, err_len)) goto done;
    if (fail(api, api->Run(s->session, NULL, input_names, (const OrtValue *const *)inputs, 3, output_names, 2, outputs), err, err_len)) goto done;
    if (copy_floats(api, outputs[0], wave, n_wave, err, err_len)) goto done;
    if (copy_floats(api, outputs[1], durations, n_durations, err, err_len)) goto done;
    result = 0;
done:
    for (int i = 0; i < 3; i++) if (inputs[i] != NULL) api->ReleaseValue(inputs[i]);
    for (int i = 0; i < 2; i++) if (outputs[i] != NULL) api->ReleaseValue(outputs[i]);
    if (result != 0) {
        free(*wave); *wave = NULL;
        free(*durations); *durations = NULL;
    }
    return result;
}

void kokoro_free(void *pointer) { free(pointer); }
