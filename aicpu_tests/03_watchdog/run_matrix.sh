#!/bin/bash
set -o pipefail
cd "$(readlink -f "$(dirname "$0")")"
set +u
CANN_HOME="${CANN_HOME:-/usr/local/Ascend/cann}"
source "$CANN_HOME/set_env.sh"
set -u
echo "######## 1. env AICPU_MODEL_TIMEOUT=600"
AICPU_MODEL_TIMEOUT=600 ./cmake_build/demo plain 45
echo "######## 2. setop"
./cmake_build/demo setop 45
echo "######## 3. manual timeout=0"
./cmake_build/demo manual 45 0
echo "######## 4. manualus"
./cmake_build/demo manualus 45
echo "######## 矩阵结束"
