cmake_minimum_required(VERSION 3.19)
project(TrackSeparator6s LANGUAGES CXX)
set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)

# Explicit external ONNX Runtime install (ABI-matched headers + library).
# No weights, network requests or runtime dependencies for the existing probe.
find_path(ONNXRUNTIME_INCLUDE_DIR onnxruntime_cxx_api.h REQUIRED)
find_library(ONNXRUNTIME_LIBRARY NAMES onnxruntime REQUIRED)
add_library(trackseparator6s STATIC TS6Engine.cpp)
target_include_directories(trackseparator6s PUBLIC "${CMAKE_CURRENT_SOURCE_DIR}" PRIVATE "${ONNXRUNTIME_INCLUDE_DIR}")
target_link_libraries(trackseparator6s PUBLIC "${ONNXRUNTIME_LIBRARY}")
option(TS6_BUILD_SMOKE "Build portable synthetic smoke executable" ON)
if(TS6_BUILD_SMOKE AND NOT CMAKE_SYSTEM_NAME STREQUAL "iOS")
    add_executable(ts6_smoke tests/smoke.cpp)
    target_link_libraries(ts6_smoke PRIVATE trackseparator6s)
    # Smoke asserts must remain active even when compiling Release.
    if(MSVC)
        target_compile_options(ts6_smoke PRIVATE /UNDEBUG)
    else()
        target_compile_options(ts6_smoke PRIVATE -UNDEBUG)
    endif()
endif()
