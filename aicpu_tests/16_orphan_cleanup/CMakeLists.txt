cmake_minimum_required(VERSION 3.16)
set(CMAKE_ASC_ARCHITECTURES "dav-2002" CACHE STRING "")
find_package(ASC REQUIRED)
find_package(AICPU REQUIRED)
project(npu_aicpu_16 LANGUAGES ASC AICPU CXX)
add_executable(demo main.asc kernel.aicpu)
add_executable(health_demo health_main.asc kernel.aicpu)
set_target_properties(demo health_demo PROPERTIES LINKER_LANGUAGE ASC)
target_link_libraries(demo PRIVATE pthread dl m)
target_link_libraries(health_demo PRIVATE pthread dl m)
target_compile_options(demo PRIVATE
    $<$<COMPILE_LANGUAGE:ASC>:--npu-arch=${CMAKE_ASC_ARCHITECTURES}>
    --cce-aicpu-launch-with-interface
)
target_compile_options(health_demo PRIVATE
    $<$<COMPILE_LANGUAGE:ASC>:--npu-arch=${CMAKE_ASC_ARCHITECTURES}>
    --cce-aicpu-launch-with-interface
)
