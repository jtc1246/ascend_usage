#!/bin/bash
set -e
set -o pipefail
cd "$(readlink -f "$(dirname "$0")")"
CANN_HOME="${CANN_HOME:-/usr/local/Ascend/cann}" # 需要新布局的 CANN (顶层有 asc/、compiler/ 和 set_env.sh)
CMAKE_BIN="${CMAKE_BIN:-cmake}"
set +u
source "$CANN_HOME/set_env.sh"
set -u
rm -rf cmake_build
mkdir cmake_build
cd cmake_build
"$CMAKE_BIN" -DCMAKE_ASC_ARCHITECTURES=dav-2002 ..
make -j
objcopy -O binary --only-section=.aicpu_binary demo aicpu_section.bin # manual 模式用
echo "✅ 编译完成"
