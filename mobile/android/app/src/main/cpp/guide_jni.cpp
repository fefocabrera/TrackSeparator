#include <jni.h>
#include <string>
#include <vector>
#include "whisper.h"

extern "C" JNIEXPORT jlong JNICALL
Java_com_trackseparator_probe_NativeGuide_create(JNIEnv *env, jclass, jstring path) {
    const char *name = env->GetStringUTFChars(path, nullptr);
    if (!name) return 0;
    auto config = whisper_context_default_params();
    config.use_gpu = false;
    auto *context = whisper_init_from_file_with_params(name, config);
    env->ReleaseStringUTFChars(path, name);
    return reinterpret_cast<jlong>(context);
}

extern "C" JNIEXPORT jbyteArray JNICALL
Java_com_trackseparator_probe_NativeGuide_run(JNIEnv *env, jclass, jlong handle,
                                               jfloatArray input, jstring language) {
    auto *context = reinterpret_cast<whisper_context *>(handle);
    if (!context || !input || !language) return nullptr;
    const int count = env->GetArrayLength(input);
    if (count < 16000 || count > 16000 * 12) return nullptr;
    std::vector<float> samples(count);
    env->GetFloatArrayRegion(input, 0, count, samples.data());
    const char *locale = env->GetStringUTFChars(language, nullptr);
    if (!locale) return nullptr;
    auto params = whisper_full_default_params(WHISPER_SAMPLING_BEAM_SEARCH);
    params.language = locale;
    params.n_threads = 2;
    params.beam_search.beam_size = 3;
    params.print_progress = params.print_realtime = params.print_timestamps = false;
    params.no_context = true;
    params.temperature_inc = 0;
    params.audio_ctx = count / 320 + 150;
    const int status = whisper_full(context, params, samples.data(), count);
    env->ReleaseStringUTFChars(language, locale);
    if (status != 0) return nullptr;
    std::string text;
    for (int i = 0; i < whisper_full_n_segments(context); ++i) {
        if (whisper_full_get_segment_no_speech_prob(context, i) <= 0.60f) {
            std::string line = whisper_full_get_segment_text(context, i);
            for (auto &character : line) if (character == '\n' || character == '\r') character = ' ';
            text += std::to_string(whisper_full_get_segment_t0(context, i) * 10) + "\t" + line + "\n";
        }
    }
    auto result = env->NewByteArray(static_cast<jsize>(text.size()));
    if (result && !text.empty())
        env->SetByteArrayRegion(result, 0, static_cast<jsize>(text.size()),
                                reinterpret_cast<const jbyte *>(text.data()));
    return result;
}

extern "C" JNIEXPORT void JNICALL
Java_com_trackseparator_probe_NativeGuide_destroy(JNIEnv *, jclass, jlong handle) {
    if (handle) whisper_free(reinterpret_cast<whisper_context *>(handle));
}
