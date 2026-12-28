#include <jni.h>
#include <algorithm>
#include <cmath>
#include <cstring>
#include <memory>
#include <vector>
#include "libstems_v1.h"

namespace {
constexpr const char* names[] = {"bass", "vocals", "other", "drums", "guitar", "piano"};
bool valid_sources(const stems_model_info_v1& info, size_t expected) {
    if ((expected != 4 && expected != 6) || info.n_sources != expected || info.audio_channels != 2)
        return false;
    for (size_t target = 0; target < expected; ++target) {
        size_t matches = 0;
        for (size_t source = 0; source < expected; ++source)
            if (info.source_names[source] && !std::strcmp(names[target], info.source_names[source])) ++matches;
        if (matches != 1) return false;
    }
    return true;
}
void fail(JNIEnv* jni, const char* message) {
    jni->ThrowNew(jni->FindClass("java/lang/IllegalStateException"), message);
}
}

extern "C" JNIEXPORT jlong JNICALL
Java_com_trackseparator_probe_NeuralEngine_open(JNIEnv* jni, jclass, jstring path, jint expected) {
    if (expected != 4 && expected != 6) { fail(jni, "Modo HTDemucs inválido"); return 0; }
    const auto* api = stems_get_api(STEMS_ABI_VERSION_1);
    if (!api) { fail(jni, "ABI libstems no disponible"); return 0; }
    try {
        stems_context_config_v1 config{};
        config.size = sizeof(config);
        api->context_config_init(&config);
        const char* model = jni->GetStringUTFChars(path, nullptr);
        if (!model) return 0;
        config.model_path = model;
        config.device = "cpu";
        config.cpu_threads = 4;
        stems_context* raw = nullptr;
        stems_error_v1 error{};
        error.size = sizeof(error);
        api->error_init(&error);
        auto status = api->context_create(&config, &raw, &error);
        jni->ReleaseStringUTFChars(path, model);
        if (status != STEMS_STATUS_OK_V1 || !raw) { fail(jni, "No se pudo abrir el modelo HTDemucs"); return 0; }
        stems_model_info_v1 info{};
        info.size = sizeof(info);
        api->model_info_init(&info);
        if (api->model_info(raw, &info, &error) != STEMS_STATUS_OK_V1 || !valid_sources(info, expected)) {
            api->context_destroy(raw);
            fail(jni, "El modelo no coincide con las pistas seleccionadas");
            return 0;
        }
        return reinterpret_cast<jlong>(raw);
    } catch (...) {
        fail(jni, "No se pudo abrir el motor neuronal");
        return 0;
    }
}

extern "C" JNIEXPORT void JNICALL
Java_com_trackseparator_probe_NeuralEngine_close(JNIEnv*, jclass, jlong handle) {
    if (handle) stems_get_api(STEMS_ABI_VERSION_1)->context_destroy(reinterpret_cast<stems_context*>(handle));
}

extern "C" JNIEXPORT jfloatArray JNICALL
Java_com_trackseparator_probe_NeuralEngine_run(JNIEnv* jni, jclass, jlong handle, jshortArray pcm) {
    const auto length = jni->GetArrayLength(pcm);
    if (length < 2 || length > 48000 * 2 * 7 || length % 2 || !handle) {
        fail(jni, "PCM estéreo inválido");
        return nullptr;
    }
    const auto* api = stems_get_api(STEMS_ABI_VERSION_1);
    auto* raw = reinterpret_cast<stems_context*>(handle);
    try {
        stems_error_v1 error{};
        error.size = sizeof(error);
        api->error_init(&error);
        stems_model_info_v1 info{};
        info.size = sizeof(info);
        api->model_info_init(&info);
        if (api->model_info(raw, &info, &error) != STEMS_STATUS_OK_V1 || !valid_sources(info, info.n_sources)) {
            fail(jni, "Modelo no reconocido"); return nullptr;
        }
        const size_t sources = info.n_sources;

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
            || result.n_sources != sources || result.sample_rate != 48000 || !result.samples) {
            fail(jni, "El modelo no devolvió las pistas estéreo esperadas"); return nullptr;
        }
        std::vector<float> ordered(length * sources);
        for (size_t target = 0; target < sources; ++target) {
            size_t source = 0;
            while (source < sources && (!info.source_names[source] || std::strcmp(names[target], info.source_names[source]))) ++source;
            if (source == sources) { fail(jni, "Etiquetas de pistas no reconocidas"); return nullptr; }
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
