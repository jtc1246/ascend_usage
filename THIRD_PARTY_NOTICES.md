# Third-Party Notices

## Huawei Ascend Samples

`demos/ascendc_add_kernel.cpp` is derived from the Ascend C Add sample in Huawei's archived Ascend Samples repository:

- Source: [gitee.com/ascend/samples](https://gitee.com/ascend/samples)
- Original path: `operator/ascendc/0_introduction/3_add_kernellaunch/AddKernelInvocationAcl/add_custom.cpp`
- Original copyright: Copyright (C) 2024 Huawei Technologies Co., Ltd. All rights reserved.
- Modifications: standalone CANN 9 build integration, fixed-shape demonstration, and self-generated Host-side test data.

The source repository is distributed under Apache License 2.0. A copy of that license is preserved at [licenses/Apache-2.0-Ascend-samples.txt](licenses/Apache-2.0-Ascend-samples.txt).

## CANN Samples (aicpu)

The CMake build configuration of the projects under `aicpu_tests/` follows the structure of the `aicpu_device_tiling` sample in Huawei's CANN Samples repository:

- Source: [gitcode.com/cann/cann-samples](https://gitcode.com/cann/cann-samples)
- Original path: `Samples/0_Introduction/04_aicpu/00_device_tiling/aicpu_device_tiling/CMakeLists.txt`
- Original license: CANN Open Software License Agreement Version 2.0
- Test sources (kernels and host programs) are written independently.

Other examples in this repository use public CANN API patterns and were validated locally; this notice does not change the licensing of Huawei CANN software, headers, or libraries, which remain subject to their own terms.
