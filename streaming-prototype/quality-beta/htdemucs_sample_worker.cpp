#include "libstems_v1.h"

#include <algorithm>
#include <array>
#include <cmath>
#include <cstdio>
#include <cstring>
#ifdef _WIN32
#include <fcntl.h>
#include <io.h>
#include <windows.h>
#else
#include <dlfcn.h>
#endif
#include <filesystem>
#include <iostream>
#include <string>
#include <vector>

namespace {
template <typename T> bool read_exact(T* dst, size_t count) {
  return std::cin.read(reinterpret_cast<char*>(dst), (std::streamsize)(count * sizeof(T))).gcount() ==
         (std::streamsize)(count * sizeof(T));
}
template <typename T> bool write_exact(const T* src, size_t count) {
  std::cout.write(reinterpret_cast<const char*>(src), (std::streamsize)(count * sizeof(T)));
  std::cout.flush();
  return (bool)std::cout;
}
}

int main(int argc, char** argv) {
  const bool six_mode = argc == 5 && std::strcmp(argv[4], "--six") == 0;
  if (argc != 4 && !six_mode) {
    std::cerr << "usage: htdemucs_sample_worker MODEL LIBSTEMS FRAMES [--six]\n";
    return 2;
  }
  const std::string model_path = argv[1];
  const std::string library_path = argv[2];
  const size_t frames = (size_t)std::stoull(argv[3]);
  if (frames == 0 || frames > 48000U * 10U) return 2;

#ifdef _WIN32
  _setmode(_fileno(stdin), _O_BINARY);
  _setmode(_fileno(stdout), _O_BINARY);
  const auto dll = std::filesystem::absolute(std::filesystem::u8path(library_path));
  auto library = LoadLibraryExW(dll.c_str(), nullptr,
      LOAD_LIBRARY_SEARCH_DLL_LOAD_DIR | LOAD_LIBRARY_SEARCH_DEFAULT_DIRS);
  if (!library) {
    std::cerr << "No se pudo abrir el motor HTDemucs: " << GetLastError() << "\n";
    return 3;
  }
  auto get_api = reinterpret_cast<const stems_api_v1* (*)(uint32_t)>(GetProcAddress(library, "stems_get_api"));
#else
  void* library = dlopen(library_path.c_str(), RTLD_NOW | RTLD_LOCAL);
  if (!library) {
    std::cerr << "No se pudo abrir el motor HTDemucs: " << dlerror() << "\n";
    return 3;
  }
  auto get_api = reinterpret_cast<const stems_api_v1* (*)(uint32_t)>(dlsym(library, "stems_get_api"));
#endif
  const stems_api_v1* api = get_api ? get_api(STEMS_ABI_VERSION_1) : nullptr;
  if (!api) {
    std::cerr << "El motor HTDemucs no expone la interfaz esperada.\n";
    return 3;
  }

  stems_context_config_v1 config{};
  config.size = sizeof(config);
  api->context_config_init(&config);
  config.model_path = model_path.c_str();
  config.device = "cpu";
  config.cpu_threads = 4;
  stems_context* context = nullptr;
  stems_error_v1 error{};
  error.size = sizeof(error);
  api->error_init(&error);
  if (api->context_create(&config, &context, &error) != STEMS_STATUS_OK_V1) {
    std::cerr << "No se pudo cargar HTDemucs: " << error.message << "\n";
    return 4;
  }

  if (!six_mode) std::cout << "MODEL_READY\n" << std::flush;
  std::vector<float> gains(six_mode ? 6U : 4U), input(frames * 2U);
  stems_request_v1 request{};
  request.size = sizeof(request);
  api->request_init(&request);
  request.input.samples = input.data();
  request.input.n_samples = frames;
  request.input.n_channels = 2;
  request.input.sample_rate = 48000;
  request.input.layout = STEMS_AUDIO_INTERLEAVED_V1;
  request.overlap = 0.0f;  // one 7.5 s HTDemucs segment per realtime block

  stems_model_info_v1 info{};
  info.size = sizeof(info);
  api->model_info_init(&info);
  const auto info_status = api->model_info(context, &info, &error);
  // Six-track sessions use the actual trained six-source model, never a
  // four-track model with dummy guitar/piano. Validate the complete name map
  // before reporting ready, regardless of the native model's output order.
  const std::array<const char*, 6> six_names = {"bass", "vocals", "other", "drums", "guitar", "piano"};
  std::array<int, 6> six_source_index;
  six_source_index.fill(-1);
  if (six_mode) {
    bool valid = info_status == STEMS_STATUS_OK_V1 && info.name &&
        std::strcmp(info.name, "htdemucs_6s") == 0 && info.n_sources == six_names.size() &&
        info.audio_channels == 2;
    if (valid) {
      for (uint32_t source = 0; source < info.n_sources; ++source) {
        const char* name = info.source_names[source];
        auto found = std::find_if(six_names.begin(), six_names.end(),
            [name](const char* expected) { return name && std::strcmp(name, expected) == 0; });
        if (found == six_names.end()) { valid = false; break; }
        const auto index = static_cast<size_t>(found - six_names.begin());
        if (six_source_index[index] != -1) { valid = false; break; }
        six_source_index[index] = static_cast<int>(source);
      }
    }
    if (!valid || std::any_of(six_source_index.begin(), six_source_index.end(),
                              [](int index) { return index < 0; })) {
      std::cerr << "Se requiere el modelo exacto HTDemucs de seis pistas.\n";
      api->context_destroy(context);
      return 5;
    }
  }
  if (six_mode) std::cout << "MODEL_READY\n" << std::flush;

  // Existing 4-stem wire protocol remains byte-for-byte compatible.
  // In --six mode: uint32 frame count (top bit requests mono vocal guide),
  // six f32 gains, interleaved stereo PCM. Reply is stereo PCM and, if
  // requested, the unmuted vocal estimate as mono PCM. All values LE.
  while (true) {
    bool voice_requested = false;
    if (six_mode) {
      uint32_t header = 0;
      if (!read_exact(&header, 1)) break;
      voice_requested = (header & 0x80000000U) != 0;
      if ((header & 0x7fffffffU) != frames) {
        std::cerr << "Tamaño de bloque HTDemucs inválido.\n";
        api->context_destroy(context);
        return 8;
      }
    }
    if (!read_exact(gains.data(), gains.size())) break;
    if (!read_exact(input.data(), input.size())) break;
    if (six_mode && (!std::all_of(gains.begin(), gains.end(), [](float x) {
          return std::isfinite(x) && x >= 0.0f && x <= 1.0f;
        }) || !std::all_of(input.begin(), input.end(), [](float x) { return std::isfinite(x); }))) {
      std::cerr << "PCM o faders HTDemucs inválidos.\n";
      api->context_destroy(context);
      return 8;
    }
    if (std::all_of(input.begin(), input.end(), [](float x) { return std::abs(x) <= 1e-7f; })) {
      if (six_mode && std::all_of(gains.begin(), gains.end(), [](float x) { return x == 0.0f; }))
        std::fill(input.begin(), input.end(), 0.0f);
      if (!write_exact(input.data(), input.size())) break;
      if (voice_requested) {
        std::vector<float> voice(frames, 0.0f);
        if (!write_exact(voice.data(), voice.size())) break;
      }
      continue;
    }
    if (six_mode && !voice_requested && std::all_of(gains.begin(), gains.end(),
                                                    [](float value) { return value == 1.0f; })) {
      if (!write_exact(input.data(), input.size())) break;
      continue;
    }
    if (six_mode && !voice_requested && std::all_of(gains.begin(), gains.end(),
                                                    [](float value) { return value == 0.0f; })) {
      std::fill(input.begin(), input.end(), 0.0f);
      if (!write_exact(input.data(), input.size())) break;
      continue;
    }
    stems_result_v1 result{};
    result.size = sizeof(result);
    api->result_init(&result);
    if (api->separate(context, &request, &result, &error) != STEMS_STATUS_OK_V1) {
      std::cerr << "Falló la separación: " << error.message << "\n";
      api->result_free(&result);
      api->context_destroy(context);
      return 6;
    }
    if (result.n_samples != frames || result.n_channels != 2 || result.n_sources < 4 ||
        (six_mode && (result.n_sources != six_names.size() || !result.samples))) {
      std::cerr << "HTDemucs devolvió un formato de audio inesperado.\n";
      api->result_free(&result);
      api->context_destroy(context);
      return 7;
    }

    std::vector<float> output(frames * 2U, 0.0f);
    std::vector<float> voice(voice_requested ? frames : 0U, 0.0f);
    if (six_mode) {
      // Compensate imperfect model reconstruction in the "other" track only.
      // This ensures unity is the original mix and all faders at zero is
      // silence, while guitar and piano each apply their own actual estimate.
      for (size_t frame = 0; frame < frames; ++frame) {
        for (size_t channel = 0; channel < 2; ++channel) {
          const size_t mix_index = frame * 2 + channel;
          double sample = static_cast<double>(gains[2]) * input[mix_index];
          for (size_t gain = 0; gain < six_names.size(); ++gain) {
            const size_t stem_index = (static_cast<size_t>(six_source_index[gain]) * 2 + channel) * frames + frame;
            const float estimate = result.samples[stem_index];
            if (!std::isfinite(estimate)) {
              std::cerr << "HTDemucs devolvió muestras no finitas.\n";
              api->result_free(&result);
              api->context_destroy(context);
              return 7;
            }
            // 'Other' absorbs the model reconstruction residual.
            sample += static_cast<double>(gains[gain] - gains[2]) * estimate;
            if (voice_requested && gain == 1) voice[frame] += estimate * 0.5f;
          }
          output[mix_index] = static_cast<float>(sample);
          if (!std::isfinite(output[mix_index]) ||
              (voice_requested && !std::isfinite(voice[frame]))) {
            std::cerr << "HTDemucs devolvió una mezcla no finita.\n";
            api->result_free(&result);
            api->context_destroy(context);
            return 7;
          }
        }
      }
    } else {
      for (size_t frame = 0; frame < frames; ++frame) {
        for (size_t channel = 0; channel < 2; ++channel) {
          const size_t mix_index = frame * 2 + channel;
          double sample = input[mix_index];
          for (uint32_t source = 0; source < result.n_sources; ++source) {
            const char* name = source < STEMS_MAX_SOURCES_V1 ? info.source_names[source] : nullptr;
            int gain_index = -1;
            if (name && std::strcmp(name, "bass") == 0) gain_index = 0;
            else if (name && std::strcmp(name, "vocals") == 0) gain_index = 1;
            else if (name && std::strcmp(name, "other") == 0) gain_index = 2;
            else if (name && std::strcmp(name, "drums") == 0) gain_index = 3;
            if (gain_index < 0) continue;
            const size_t stem_index = ((size_t)source * 2 + channel) * frames + frame;
            sample += ((double)gains[gain_index] - 1.0) * result.samples[stem_index];
          }
          output[mix_index] = (float)sample;
        }
      }
    }
    float peak = 0.0f;
    for (float value : output) peak = std::max(peak, std::abs(value));
    const bool all_unity = std::all_of(gains.begin(), gains.end(), [](float value) { return value >= 0.99999f; });
    if (!all_unity && peak > 0.98f) {
      const float scale = 0.98f / peak;
      for (float& value : output) value *= scale;
    }
    api->result_free(&result);
    if (!write_exact(output.data(), output.size())) break;
    if (voice_requested && !write_exact(voice.data(), voice.size())) break;
  }

  api->context_destroy(context);
  return 0;
}
