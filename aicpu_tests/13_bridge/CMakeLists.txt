cmake_minimum_required(VERSION 3.16)
set(CMAKE_ASC_ARCHITECTURES "dav-2002" CACHE STRING "")
find_package(ASC REQUIRED)
find_package(AICPU REQUIRED)
project(npu_aicpu_13 LANGUAGES ASC AICPU CXX)
add_executable(demo main.asc core.asc kernel.aicpu)
add_executable(demo2 bridge2.asc core.asc)
foreach(tgt demo demo2)
set_target_properties(${tgt} PROPERTIES LINKER_LANGUAGE ASC)
target_link_libraries(${tgt} PRIVATE pthread dl m)
target_compile_options(${tgt} PRIVATE
    $<$<COMPILE_LANGUAGE:ASC>:--npu-arch=${CMAKE_ASC_ARCHITECTURES}>
    --cce-aicpu-launch-with-interface
)
endforeach()
