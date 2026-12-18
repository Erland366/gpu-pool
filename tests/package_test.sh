#!/bin/bash
# Test of the uv tool: build the package, install it into a private tool folder, and use gpu-pool / gpu-run /
# gpu-build from two project folders sharing one queue. CPU only (fake rocm-smi, fake apptainer).
#   bash tests/package_test.sh      (needs uv and network access to PyPI for the build backend)
set -uo pipefail
here=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d)
cleanup() {
  [[ -d $work/q ]] && touch "$work/q/main.stop"
  for _ in $(seq 1 30); do pgrep -f "gpu_pool/pool.sh run" | while read -r p; do [[ $(readlink /proc/$p/cwd 2>/dev/null) == "$work"* ]] && echo x; done | grep -q x || break; sleep 1; done
  rm -rf "$work"
}
trap cleanup EXIT
fails=0
check() { local what=$1; shift; if "$@"; then echo "ok   $what"; else echo "FAIL $what"; fails=$((fails + 1)); fi; }

uv build -q --wheel -o "$work/dist" "$here" || { echo "FAIL uv build"; exit 1; }
export UV_TOOL_DIR="$work/uvtools" UV_TOOL_BIN_DIR="$work/bin"
uv tool install -q "$work"/dist/*.whl || { echo "FAIL uv tool install"; exit 1; }
mkdir -p "$work/fake"
printf '#!/bin/bash\nfor i in 0 1 2 3 4 5 6 7; do printf "GPU[%%s]\\t\\t: GPU use (%%%%): 0\\n" $i; done\n' > "$work/fake/rocm-smi"
printf '#!/bin/bash\necho "CONTAINER $*"\n' > "$work/fake/apptainer"
chmod +x "$work/fake/"*
export PATH="$work/bin:$work/fake:$PATH" GPU_POOL_HOME="$work/q" POOL_SCAN_ROOT="$work" HB_EVERY=1
unset POOL_DIR

check "the three commands are installed" bash -c "command -v gpu-pool && command -v gpu-run && command -v gpu-build" > /dev/null
check "gpu-pool --help is the short overview, under its own name" bash -c "gpu-pool --help | head -1 | grep -q '^gpu-pool: a GPU job queue' && [[ \$(gpu-pool --help | wc -l) -lt 35 ]]"
check "gpu-pool submit --help explains --gpus" bash -c "gpu-pool submit --help | grep -q 'how many GPUs the job gets'"
check "gpu-pool help all is the full reference" bash -c "gpu-pool help all | grep -q 'Installed as a uv tool'"
check "gpu-run --help and gpu-build --help are short, under their own names" bash -c "gpu-run --help | head -1 | grep -q '^gpu-run:' && gpu-build --help | head -1 | grep -q '^gpu-build:'"
mkdir -p "$work/projA" "$work/projB"
(cd "$work/projA" && gpu-pool submit --name a --gpus 0 -- 'pwd > where.txt' > /dev/null)
(cd "$work/projB" && touch ready && gpu-pool submit --name b --gpus 0 --after ok:a,ready -- 'pwd > where.txt' > /dev/null)
check "jobs from two projects go into the one queue in GPU_POOL_HOME" bash -c "[[ \$(grep -c . '$work/q/main.txt') == 2 ]]"
check "a file dependency becomes a full path" grep -q "ok:a,$work/projB/ready" "$work/q/main.txt"
(cd "$work" && gpu-pool start --gpus 6 > /dev/null)
check "a runner started anywhere serves the shared queue" bash -c "gpu-pool runners | grep -q 'GPUs 6 '"
out=$(gpu-pool watch 90)
check "both jobs succeed" bash -c "[[ '$out' == DONE* ]] && gpu-pool status | grep -q '^b .*done exit 0'"
check "each job ran in the folder it was submitted from" bash -c \
  "[[ \$(cat '$work/projA/where.txt') == '$work/projA' && \$(cat '$work/projB/where.txt') == '$work/projB' ]]"
check "job logs are in the shared queue folder" bash -c "ls '$work'/q/logs/a_*Z.log > /dev/null"
gpu-pool stop > /dev/null

mkdir -p "$work/projC/containers" && cd "$work/projC" && git init -q && echo x > f && git add f && git -c user.email=t@t -c user.name=t commit -qm i
echo img > containers/img.sif
SLURM_JOB_ID=1 RUN_VENDOR=amd gpu-run --gpu 0 --log t --image img -- true > /dev/null 2>&1
check "gpu-run works in the current project and logs the gpu-pool version" bash -c "head -1 logs/t_*Z.log | grep -q 'gpu_pool=2.5.0'"
echo "Bootstrap: docker" > containers/img2.def
check "gpu-build works in the current project" bash -c "RUN_VENDOR=amd gpu-build --print --image img2 2>/dev/null | grep 'img2: containers/img2.def -> containers/img2.sif' > /dev/null"
cd "$work"
if (( fails )); then echo "$fails check(s) failed"; exit 1; fi
echo "all checks passed"
