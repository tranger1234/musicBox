cmake_minimum_required(VERSION 3.22)
project(musicbox_whisper)

# whisper.cpp 固定版本，与 Windows 版同一引擎、同一套 ggml 模型文件。
# 构建时由 FetchContent 拉取源码（CI 与本地均需联网），静态编入 JNI 库。
include(FetchContent)
set(WHISPER_BUILD_TESTS OFF CACHE BOOL "" FORCE)
set(WHISPER_BUILD_EXAMPLES OFF CACHE BOOL "" FORCE)
set(WHISPER_BUILD_SERVER OFF CACHE BOOL "" FORCE)
set(GGML_NATIVE OFF CACHE BOOL "" FORCE)
set(GGML_OPENMP OFF CACHE BOOL "" FORCE)
set(BUILD_SHARED_LIBS OFF CACHE BOOL "" FORCE)
FetchContent_Declare(
    whisper_cpp
    GIT_REPOSITORY https://github.com/ggml-org/whisper.cpp.git
    GIT_TAG v1.9.5
    GIT_SHALLOW TRUE
)
FetchContent_MakeAvailable(whisper_cpp)

add_library(musicbox_whisper SHARED whisper_jni.cpp)
target_compile_features(musicbox_whisper PRIVATE cxx_std_17)
target_link_libraries(musicbox_whisper PRIVATE whisper android log)
