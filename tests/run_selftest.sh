#!/bin/bash
# Self-test for run.sh: no GPU, no container. Fake apptainer, singularity, srun and nvidia-smi on PATH record what
# they were called with; a throwaway git repository plays the project.   bash tests/run_selftest.sh  (a few seconds)
set -uo pipefail
here=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
R="$here/run.sh"
fails=0
check() { local what=$1; shift; if "$@"; then echo "ok   $what"; else echo "FAIL $what"; fails=$((fails + 1)); fi; }

mkdir -p "$work/bin" "$work/proj/containers"
cat > "$work/bin/apptainer" <<'EOF'
#!/bin/bash
echo "CONTAINER $*"; exit "${FAKE_EXIT:-0}"
EOF
cp "$work/bin/apptainer" "$work/bin/singularity"
cat > "$work/bin/srun" <<'EOF'
#!/bin/bash
echo "SRUN $*" | cut -d' ' -f1-4; while [[ $1 == -* ]]; do shift; done; exec "$@"
EOF
cat > "$work/bin/nvidia-smi" <<'EOF'
#!/bin/bash
[[ $1 == -L ]] && { echo "GPU 0: fake"; exit 0; }
[[ -n ${FAKE_HANG:-} ]] && sleep 30
[[ -n ${FAKE_FAIL:-} ]] && { echo "No devices were found"; exit 6; }
if [[ $* == *uuid,name,driver_version* ]]; then for i in 0 1 2 3; do echo "GPU-uuid-$i, NVIDIA A100-SXM4-40GB, 570.195.03"; done
elif [[ $* == *uuid,temperature.gpu,compute_mode,pstate* ]]; then
  for i in 0 1 2 3; do if [[ $i == "${FAKE_ERR_GPU:-}" ]]; then echo "GPU-uuid-$i, [Unknown Error], ERR!, [Unknown Error]"; else echo "GPU-uuid-$i, 35, Default, P0"; fi; done
else for i in 0 1 2 3; do echo "$i, GPU-uuid-$i"; done; fi
EOF
chmod +x "$work/bin/"*
cd "$work/proj" && git init -q && echo a > a.txt && git add a.txt && git -c user.email=t@t -c user.name=t commit -qm init
echo image > containers/img.sif; echo image > containers/img-cuda.sif
export PATH="$work/bin:$PATH"
P=$(pwd -P)
commit=$(git rev-parse HEAD)

out=$(SLURM_JOB_ID=5 RUN_VENDOR=amd "$R" --print --gpu 3 --log t1 img python a.py --x 1)
check "AMD inside the job: direct, clean env, GPU, offline, provenance, pwd" test "$out" = \
  "apptainer exec --cleanenv --env HIP_VISIBLE_DEVICES=3 --env HF_HUB_OFFLINE=1 --env RUN_GIT_COMMIT=$commit --env RUN_GIT_DIRTY=0 --pwd $P $P/containers/img.sif python a.py --x 1 "
out=$(env -u SLURM_JOB_ID RUN_VENDOR=amd "$R" --print --gpu 0 --log t2 img true)
check "outside any Slurm job it still runs right here (no srun)" bash -c "[[ '$out' == 'apptainer exec --cleanenv '* ]]"
out=$(SLURM_JOB_ID=5 RUN_VENDOR=nvidia CUDA_VISIBLE_DEVICES=2,3 "$R" --print --gpu 1 --log t6 img true)
check "NVIDIA: --nv, private HOME and /tmp, GPU 1 of the allocation resolved to its UUID" bash -c \
  "[[ '$out' == 'apptainer exec --nv --cleanenv --no-mount tmp\\,cwd --home '* && '$out' == *'--env CUDA_VISIBLE_DEVICES=GPU-uuid-3 '* ]]"
check "NVIDIA: a GPU outside the allocation is refused" bash -c \
  "! SLURM_JOB_ID=5 RUN_VENDOR=nvidia CUDA_VISIBLE_DEVICES=2,3 '$R' --print --gpu 2 --log t7 img true 2>/dev/null"
check "NVIDIA: without CUDA_VISIBLE_DEVICES (no allocation's GPUs) is refused" bash -c \
  "! env -u CUDA_VISIBLE_DEVICES RUN_VENDOR=nvidia '$R' --print --gpu 0 --log t8 img true 2>/dev/null"

cat > containers/run.conf <<'EOF'
IMAGE_SUFFIX_NVIDIA=-cuda
GIT_ENV_PREFIX=PROJ
ENV=(PYTHONPATH=$REPO/src HF_HUB_OFFLINE=1)
ROCM=1
pre_run() {
  [[ $IMAGE == img ]] || return 0
  extra=$(mktemp -d "$LOG_DIR/.extra.XXXXXX"); CLEANUP+=("$extra")
  ENV+=(EXTRA_DIR=$extra)
}
EOF
git add containers/run.conf && git -c user.email=t@t -c user.name=t commit -qm conf
commit=$(git rev-parse HEAD)
out=$(SLURM_JOB_ID=5 RUN_VENDOR=amd "$R" --print --gpu 1 --log t9 img true)
check "run.conf: ENV order, --rocm, prefix and pre_run additions" bash -c \
  "[[ '$out' == 'apptainer exec --cleanenv --rocm --env HIP_VISIBLE_DEVICES=1 --env PYTHONPATH=$P/src --env HF_HUB_OFFLINE=1 --env EXTRA_DIR='*'--env PROJ_GIT_COMMIT=$commit --env PROJ_GIT_DIRTY=0 '* ]]"
out=$(SLURM_JOB_ID=5 RUN_VENDOR=nvidia CUDA_VISIBLE_DEVICES=0 "$R" --print --gpu 0 --log t10 img true)
check "run.conf: the NVIDIA image suffix" bash -c "[[ '$out' == *'$P/containers/img-cuda.sif true '* ]]"

SLURM_JOB_ID=5 RUN_VENDOR=amd FAKE_EXIT=4 "$R" --gpu 2 --log real img python a.py > out.txt 2>&1; code=$?
check "a real run returns the command's exit code" test "$code" = 4
check "its log has the header and the command's output" bash -c \
  "head -1 logs/real_*.log | grep -q 'vendor=amd gpu=2 device=2 image=img image_sha256=[0-9a-f]\{64\} commit=$commit dirty=0 job=5' && grep -q '^CONTAINER exec' logs/real_*.log"
check "the image's SHA-256 is cached next to it" bash -c "[[ -f containers/img.sif.sha256 ]] && sha256sum -c --quiet <(sed 's| | |' containers/img.sif.sha256 | sed 's|  |  containers/|')"
check "pre_run's CLEANUP is removed after the run" bash -c "! ls -d logs/.extra.* > /dev/null 2>&1"
sleep 1; SLURM_JOB_ID=5 RUN_VENDOR=amd "$R" --gpu 2 --log real img true > /dev/null 2>err.txt
check "a NAME used again gets its own time-stamped log; the first is kept" bash -c "[[ \$(ls logs/real_*.log | wc -l) == 2 ]]"
check "the log's path is printed when the run starts" grep -q '^log: logs/real_[0-9T]*Z.log$' err.txt
echo b >> a.txt
SLURM_JOB_ID=5 RUN_VENDOR=amd "$R" --gpu 0 --log dirty img true > /dev/null 2>&1
env -u SLURM_JOB_ID RUN_VENDOR=amd "$R" --gpu 0 --log nojob img true > /dev/null 2>&1
check "the log says job=none outside an allocation" bash -c "head -1 logs/nojob_*.log | grep -q 'job=none'"
check "uncommitted changes are recorded as dirty" bash -c "head -1 logs/dirty_*.log | grep -q 'dirty=1' && grep -q 'PROJ_GIT_DIRTY=1' logs/dirty_*.log"
check "a missing image is refused" bash -c "! SLURM_JOB_ID=5 RUN_VENDOR=amd '$R' --print --gpu 0 --log t11 nope true 2>/dev/null"

echo '[[ -n ${TEST_PWD:-} ]] && CONTAINER_PWD=$TEST_PWD' >> containers/run.conf
git -c user.email=t@t -c user.name=t commit -qam pwd
out=$(SLURM_JOB_ID=5 RUN_VENDOR=amd TEST_PWD=/repo "$R" --print --gpu 0 --log t12 img true)
check "CONTAINER_PWD sets the starting folder inside the container" bash -c "[[ '$out' == *'--pwd /repo $P/containers/img.sif true '* ]]"

git checkout -q a.txt
SLURM_JOB_ID=7 RUN_VENDOR=nvidia CUDA_VISIBLE_DEVICES=2,3 "$R" --gpu 0 --log nvreal img true > /dev/null 2>&1
check "NVIDIA: the log records the GPU's name, UUID and driver" bash -c \
  "sed -n 2p logs/nvreal_*.log | grep -q '^# gpu_name=NVIDIA_A100-SXM4-40GB gpu_uuid=GPU-uuid-2 driver=570.195.03$'"
echo c >> a.txt
check "--clean refuses uncommitted changes" bash -c "! SLURM_JOB_ID=5 RUN_VENDOR=amd '$R' --clean --gpu 0 --log cl1 img true 2>/dev/null"
git checkout -q a.txt
check "--clean runs on a clean checkout" bash -c "SLURM_JOB_ID=5 RUN_VENDOR=amd '$R' --clean --gpu 0 --log cl2 img true > /dev/null 2>&1"
echo 'RUNTIME_NVIDIA=singularity' >> containers/run.conf
git -c user.email=t@t -c user.name=t commit -qam pin
out=$(SLURM_JOB_ID=5 RUN_VENDOR=nvidia CUDA_VISIBLE_DEVICES=0 "$R" --print --gpu 0 --log t13 img true)
check "RUNTIME_NVIDIA pins the NVIDIA runtime" bash -c "[[ '$out' == 'singularity exec --nv '* ]]"
out=$(SLURM_JOB_ID=5 RUN_VENDOR=amd "$R" --print --gpu 0 --log t14 img true)
check "and leaves the AMD runtime alone" bash -c "[[ '$out' == 'apptainer exec '* ]]"
mkdir -p "$work/copy/tools" && cp -r containers "$work/copy/" && cp "$R" "$work/copy/tools/run.sh"
(cd "$work/copy" && SLURM_JOB_ID=5 RUN_VENDOR=amd RUN_GIT_COMMIT=abc123 RUN_GIT_DIRTY=0 tools/run.sh --gpu 0 --log copy img true > /dev/null 2>&1)
check "a copy without .git runs, with the commit passed in" bash -c "head -1 $work/copy/logs/copy_*.log | grep -q 'commit=abc123 dirty=0'"
check "a copy without .git and no commit given records unknown, and --clean refuses it" bash -c \
  "cd '$work/copy' && SLURM_JOB_ID=5 RUN_VENDOR=amd tools/run.sh --gpu 0 --log copy2 img true > /dev/null 2>&1 && head -1 logs/copy2_*.log | grep -q 'commit=unknown dirty=unknown' && ! SLURM_JOB_ID=5 RUN_VENDOR=amd tools/run.sh --clean --gpu 0 --log copy3 img true 2>/dev/null"

out=$(SLURM_JOB_ID=5 RUN_VENDOR=nvidia CUDA_VISIBLE_DEVICES=2,3 FAKE_ERR_GPU=3 "$R" --print --gpu 1 --log t15 img true 2>&1)
check "NVIDIA: a GPU whose state reads ERR! is refused, naming node and GPU" bash -c "[[ '$out' == *'GPU GPU-uuid-3 on '*'looks faulty'*'--exclude='* ]]"
check "NVIDIA: another, healthy GPU on that node is still used" bash -c \
  "SLURM_JOB_ID=5 RUN_VENDOR=nvidia CUDA_VISIBLE_DEVICES=2,3 FAKE_ERR_GPU=3 '$R' --print --gpu 0 --log t16 img true > /dev/null"
start=$(date +%s)
out=$(SLURM_JOB_ID=5 RUN_VENDOR=nvidia CUDA_VISIBLE_DEVICES=0 FAKE_HANG=1 RUN_SMI_TIMEOUT=2 "$R" --print --gpu 0 --log t17 img true 2>&1)
check "NVIDIA: a hanging nvidia-smi fails fast with a clear message" bash -c \
  "[[ '$out' == *'nvidia-smi did not answer within 2 s'* && \$(( \$(date +%s) - $start )) -lt 10 ]]"

a1=$(SLURM_JOB_ID=5 RUN_VENDOR=amd "$R" --print --gpu 1 --log k1 img python x.py --y 2)
a2=$(SLURM_JOB_ID=5 RUN_VENDOR=amd "$R" --print --gpu 1 --log k1 --image img -- python x.py --y 2)
a3=$(SLURM_JOB_ID=5 RUN_VENDOR=amd "$R" --print --image img --gpu 1 --log k1 python x.py --y 2)
mask() { sed -E 's/EXTRA_DIR=[^ ]*/EXTRA_DIR=X/' <<< "$1"; }
a1=$(mask "$a1") a2=$(mask "$a2") a3=$(mask "$a3")
check "--image NAME -- COMMAND gives the same run as the older positional form" bash -c "[[ -n '$a1' && '$a1' == '$a2' && '$a1' == '$a3' ]]"

out=$(SLURM_JOB_ID=5 RUN_VENDOR=nvidia CUDA_VISIBLE_DEVICES=0 FAKE_FAIL=1 "$R" --print --gpu 0 --log t18 img true 2>&1); code=$?
check "NVIDIA: a failing nvidia-smi stops the run with its exit code, output and node" bash -c \
  "[[ $code != 0 && '$out' == *'nvidia-smi failed (exit 6) on '*'No devices were found'*'--exclude='* ]]"

if (( fails )); then echo "$fails check(s) failed"; exit 1; fi
echo "all checks passed"
