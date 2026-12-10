#!/bin/bash
set -e
set -o pipefail
cd "$(readlink -f "$(dirname "$0")")"
set +u
CANN_HOME="${CANN_HOME:-/usr/local/Ascend/cann}"
source "$CANN_HOME/set_env.sh"
set -u
export LD_LIBRARY_PATH=/usr/local/Ascend/driver/lib64/driver:/usr/local/Ascend/driver/lib64/common:${LD_LIBRARY_PATH:-}
start=$(date +%s)
./cmake_build/demo > run_launcher.log 2>&1 &
pid=$!
sleep 4
wait "$pid"
echo "launcher_exit=$? elapsed=$(($(date +%s)-start))s"
show_usage() {
    echo "==== t=$(($(date +%s)-start))s AICPU 使用率"
    /usr/local/bin/npu-smi info -t usages -i 58496 -c 0
}
show_usage
for t in 10 15; do
    now=$(($(date +%s)-start))
    if [ "$t" -gt "$now" ]; then sleep $((t-now)); fi
    show_usage
    if [ "$t" = 15 ]; then
        echo "==== t=$t 新进程健康检查"
        timeout -s KILL 30 ./cmake_build/health_demo
    fi
done
echo "✅ 观察结束"
