cmake_minimum_required(VERSION 3.22)
project(live_track_guide LANGUAGES C CXX)

include(FetchContent)
set(BUILD_SHARED_LIBS OFF CACHE BOOL "" FORCE)
set(WHISPER_BUILD_EXAMPLES OFF CACHE BOOL "" FORCE)
set(WHISPER_BUILD_TESTS OFF CACHE BOOL "" FORCE)
set(GGML_OPENMP OFF CACHE BOOL "" FORCE)
set(GGML_NATIVE OFF CACHE BOOL "" FORCE)
FetchContent_Declare(whisper URL
    https://codeload.github.com/ggml-org/whisper.cpp/zip/4979e04f5dcaccb36057e059bbaed8a2f5288315
    URL_HASH SHA256=2680e3f147301f5497682e29642541f7355170a369ff5fe6207db4141a153194)
FetchContent_MakeAvailable(whisper)

add_library(live_track_guide SHARED guide_jni.cpp)
target_compile_features(live_track_guide PRIVATE cxx_std_17)
target_link_libraries(live_track_guide PRIVATE whisper log)
target_link_options(live_track_guide PRIVATE "LINKER:-z,max-page-size=16384")
