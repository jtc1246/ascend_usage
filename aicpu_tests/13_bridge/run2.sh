#!/bin/bash
set -e
set -o pipefail
cd "$(readlink -f "$(dirname "$0")")"
CANN_HOME="${CANN_HOME:-/usr/local/Ascend/cann}"
set +u
source "$CANN_HOME/set_env.sh"
set -u
./cmake_build/demo2 "$@"
