#include <jni.h>
#include <algorithm>
#include <cmath>
#include <cstring>
#include <memory>
#include <vector>
#include "libstems_v1.h"

namespace {
void fail(JNIEnv* jni, const char* message) {
    jni->ThrowNew(jni->FindClass("java/lang/IllegalStateException"), message);
}
}

extern "C" JNIEXPORT jfloatArray JNICALL
Java_com_trackseparator_probe_NeuralEngine_separate(JNIEnv* jni, jclass, jstring path, jshortArray pcm) {
    const auto length = jni->GetArrayLength(pcm);
    if (length < 2 || length > 48000 * 2 * 7 || length % 2) {
        fail(jni, "PCM estéreo inválido");
        return nullptr;
    }
    const auto* api = stems_get_api(STEMS_ABI_VERSION_1);
    if (!api) { fail(jni, "ABI libstems no disponible"); return nullptr; }
    try {
        stems_context_config_v1 config{};
        config.size = sizeof(config);
        api->context_config_init(&config);
        const char* model = jni->GetStringUTFChars(path, nullptr);
        if (!model) return nullptr;
        config.model_path = model;
        config.device = "cpu";
        config.cpu_threads = 4;
        stems_context* raw = nullptr;
        stems_error_v1 error{};
        error.size = sizeof(error);
        api->error_init(&error);
        auto status = api->context_create(&config, &raw, &error);
        jni->ReleaseStringUTFChars(path, model);
        if (status != STEMS_STATUS_OK_V1 || !raw) { fail(jni, "No se pudo abrir el modelo HTDemucs"); return nullptr; }
        std::unique_ptr<stems_context, decltype(api->context_destroy)> context(raw, api->context_destroy);
        stems_model_info_v1 info{};
        info.size = sizeof(info);
        api->model_info_init(&info);
        if (api->model_info(raw, &info, &error) != STEMS_STATUS_OK_V1) { fail(jni, "Modelo no reconocido"); return nullptr; }

        std::vector<jshort> samples(length);
        jni->GetShortArrayRegion(pcm, 0, length, samples.data());
        if (jni->ExceptionCheck()) return nullptr;
        std::vector<float> input(length);
        std::transform(samples.begin(), samples.end(), input.begin(), [](jshort x) { return x / 32768.f; });
        stems_request_v1 request{};
        request.size = sizeof(request);
        api->request_init(&request);
        request.input.samples = input.data();
        request.input.n_samples = length / 2;
        request.input.n_channels = 2;
        request.input.sample_rate = 48000;
        request.input.layout = STEMS_AUDIO_INTERLEAVED_V1;
        request.overlap = 0;
        stems_result_v1 result{};
        result.size = sizeof(result);
        api->result_init(&result);
        std::unique_ptr<stems_result_v1, decltype(api->result_free)> output(&result, api->result_free);
        if (api->separate(raw, &request, &result, &error) != STEMS_STATUS_OK_V1
            || result.n_samples != request.input.n_samples || result.n_channels != 2
            || result.n_sources != 4 || info.n_sources != 4 || !result.samples) {
            fail(jni, "El modelo no devolvió 4 pistas estéreo HTDemucs"); return nullptr;
        }
        constexpr const char* names[] = {"bass", "vocals", "other", "drums"};
        std::vector<float> ordered(length * 4);
        for (size_t target = 0; target < 4; ++target) {
            size_t source = 0;
            while (source < 4 && (!info.source_names[source] || std::strcmp(names[target], info.source_names[source]))) ++source;
            if (source == 4) { fail(jni, "Etiquetas de pistas no reconocidas"); return nullptr; }
            for (size_t frame = 0; frame < request.input.n_samples; ++frame)
                for (size_t channel = 0; channel < 2; ++channel) {
                    const float value = result.samples[(source * 2 + channel) * request.input.n_samples + frame];
                    if (!std::isfinite(value)) { fail(jni, "El modelo devolvió muestras inválidas"); return nullptr; }
                    ordered[target * length + frame * 2 + channel] = value;
                }
        }
        auto out = jni->NewFloatArray(ordered.size());
        if (out) jni->SetFloatArrayRegion(out, 0, ordered.size(), ordered.data());
        return out;
    } catch (...) {
        fail(jni, "Falló el motor neuronal");
        return nullptr;
    }
}
