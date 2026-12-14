#include "libstems_v1.h"

#include <algorithm>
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
  if (argc != 4) {
    std::cerr << "usage: htdemucs_sample_worker MODEL LIBSTEMS FRAMES\n";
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

  std::cout << "MODEL_READY\n" << std::flush;
  std::vector<float> gains(4), input(frames * 2U);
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
  api->model_info(context, &info, &error);

  while (read_exact(gains.data(), gains.size())) {
    if (!read_exact(input.data(), input.size())) break;
    if (std::all_of(input.begin(), input.end(), [](float x) { return std::abs(x) <= 1e-7f; })) {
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
    if (result.n_samples != frames || result.n_channels != 2 || result.n_sources < 4) {
      std::cerr << "HTDemucs devolvió un formato de audio inesperado.\n";
      api->result_free(&result);
      api->context_destroy(context);
      return 7;
    }

    std::vector<float> output(frames * 2U, 0.0f);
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
    float peak = 0.0f;
    for (float value : output) peak = std::max(peak, std::abs(value));
    const bool all_unity = std::all_of(gains.begin(), gains.end(), [](float value) { return value >= 0.99999f; });
    if (!all_unity && peak > 0.98f) {
      const float scale = 0.98f / peak;
      for (float& value : output) value *= scale;
    }
    api->result_free(&result);
    if (!write_exact(output.data(), output.size())) break;
  }

  api->context_destroy(context);
  return 0;
}
