cmake_minimum_required(VERSION 3.22)
project(musicbox_whisper)

# whisper.cpp 固定版本，与 Windows 版同一引擎、同一套 ggml 模型文件。
#
# 双变体构建（v1.2.2 起，修 v1.2.1 真机一识别就闪退）：
# v1.2.1 把 ggml 按 armv8.2-a+fp16+dotprod 编译，该 -march 还会带出
# LSE 原子指令（ldadd/cas/swp）；Kotlin 侧只查了 asimdhp，
# 芯片有 FP16 但没有 dotprod（asimddp）/LSE（atomics）时，
# 第一次 ggml 计算就执行非法指令 SIGILL，表现为一点识别立刻闪退。
# 现在编两个变体，运行时按 /proc/cpuinfo 全核特性二选一加载：
#   libmusicbox_whisper_fast.so —— armv8-a+fp16（需全核 asimdhp；不用 dotprod/LSE，
#                                 骁龙 8 Elite 真机 v1.2.1 立刻闪退，dotprod 内核嫌疑未排除，先避开）
#   libmusicbox_whisper.so      —— armv8-a 基线（所有 arm64 都能跑）
# 两库导出同名 JNI 符号，只加载其中一个。
include(FetchContent)
include(ExternalProject)

FetchContent_Declare(
    whisper_cpp
    GIT_REPOSITORY https://github.com/ggml-org/whisper.cpp.git
    GIT_TAG v1.9.5
    GIT_SHALLOW TRUE
)
FetchContent_GetProperties(whisper_cpp)
if(NOT whisper_cpp_POPULATED)
    FetchContent_Populate(whisper_cpp)
endif()

# 每个变体用 ExternalProject 独立配置 whisper.cpp，
# 静态库产物直接从其构建目录链接（install 规则不含 ggml 静态库）。
function(add_whisper_variant variant_name lib_name arm_arch)
    set(ep_binary_dir ${CMAKE_CURRENT_BINARY_DIR}/whisper_${variant_name}-build)
    set(ep_args
        -DCMAKE_TOOLCHAIN_FILE=${CMAKE_TOOLCHAIN_FILE}
        -DANDROID_ABI=${ANDROID_ABI}
        -DANDROID_PLATFORM=${ANDROID_PLATFORM}
        -DCMAKE_BUILD_TYPE=${CMAKE_BUILD_TYPE}
        -DWHISPER_BUILD_TESTS=OFF
        -DWHISPER_BUILD_EXAMPLES=OFF
        -DWHISPER_BUILD_SERVER=OFF
        -DGGML_NATIVE=OFF
        -DGGML_OPENMP=OFF
        -DBUILD_SHARED_LIBS=OFF
        -DCMAKE_POSITION_INDEPENDENT_CODE=ON
    )
    if(arm_arch)
        list(APPEND ep_args -DGGML_CPU_ARM_ARCH=${arm_arch})
    endif()
    ExternalProject_Add(whisper_${variant_name}
        SOURCE_DIR ${whisper_cpp_SOURCE_DIR}
        BINARY_DIR ${ep_binary_dir}
        CMAKE_ARGS ${ep_args}
        BUILD_COMMAND ${CMAKE_COMMAND} --build <BINARY_DIR> --target whisper -j4
        INSTALL_COMMAND ""
        BUILD_BYPRODUCTS
            ${ep_binary_dir}/src/libwhisper.a
            ${ep_binary_dir}/ggml/src/libggml.a
            ${ep_binary_dir}/ggml/src/libggml-cpu.a
            ${ep_binary_dir}/ggml/src/libggml-base.a
    )
    add_library(${lib_name} SHARED whisper_jni.cpp)
    add_dependencies(${lib_name} whisper_${variant_name})
    target_compile_features(${lib_name} PRIVATE cxx_std_17)
    target_include_directories(${lib_name} PRIVATE
        ${whisper_cpp_SOURCE_DIR}/include
        ${whisper_cpp_SOURCE_DIR}/ggml/include
    )
    target_link_libraries(${lib_name} PRIVATE
        -Wl,--start-group
        ${ep_binary_dir}/src/libwhisper.a
        ${ep_binary_dir}/ggml/src/libggml.a
        ${ep_binary_dir}/ggml/src/libggml-cpu.a
        ${ep_binary_dir}/ggml/src/libggml-base.a
        -Wl,--end-group
        android log dl m
    )
endfunction()

add_whisper_variant(base musicbox_whisper "")
if(ANDROID_ABI STREQUAL "arm64-v8a")
    add_whisper_variant(fast musicbox_whisper_fast "armv8-a+fp16")
endif()
