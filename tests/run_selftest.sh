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
for i in 0 1 2 3; do echo "$i, GPU-uuid-$i"; done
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
echo "0::/system.slice/slurmstepd.scope/job_777/step_extern" > "$work/cg"
out=$(env -u SLURM_JOB_ID RUN_VENDOR=amd RUN_CGROUP_FILE="$work/cg" "$R" --print --gpu 0 --log t2 img true)
check "AMD from an adopted ssh session: srun step of the cgroup's job" bash -c "[[ '$out' == 'srun --jobid=777 --overlap -n1 apptainer exec'* ]]"
check "AMD: a named job that disagrees with the cgroup is refused" bash -c \
  "! env -u SLURM_JOB_ID RUN_VENDOR=amd RUN_CGROUP_FILE='$work/cg' RUN_JOBID=9 '$R' --print --gpu 0 --log t3 img true 2>/dev/null"
out=$(env -u SLURM_JOB_ID RUN_VENDOR=amd RUN_CGROUP_FILE=/nonexistent RUN_JOBID=9 "$R" --print --gpu 0 --log t4 img true)
check "AMD: a named job is used when the cgroup names none" bash -c "[[ '$out' == 'srun --jobid=9 '* ]]"
check "AMD: no job anywhere is refused" bash -c \
  "! env -u SLURM_JOB_ID -u RUN_JOBID RUN_VENDOR=amd RUN_CGROUP_FILE=/nonexistent '$R' --print --gpu 0 --log t5 img true 2>/dev/null"

out=$(SLURM_JOB_ID=5 RUN_VENDOR=nvidia CUDA_VISIBLE_DEVICES=2,3 "$R" --print --gpu 1 --log t6 img true)
check "NVIDIA: --nv, private HOME and /tmp, GPU 1 of the allocation resolved to its UUID" bash -c \
  "[[ '$out' == 'apptainer exec --nv --cleanenv --no-mount tmp\\,cwd --home '* && '$out' == *'--env CUDA_VISIBLE_DEVICES=GPU-uuid-3 '* ]]"
check "NVIDIA: a GPU outside the allocation is refused" bash -c \
  "! SLURM_JOB_ID=5 RUN_VENDOR=nvidia CUDA_VISIBLE_DEVICES=2,3 '$R' --print --gpu 2 --log t7 img true 2>/dev/null"
check "NVIDIA: outside a Slurm job is refused" bash -c \
  "! env -u SLURM_JOB_ID RUN_VENDOR=nvidia CUDA_VISIBLE_DEVICES=0 '$R' --print --gpu 0 --log t8 img true 2>/dev/null"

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
  "head -1 logs/real.log | grep -q 'vendor=amd gpu=2 device=2 image=img image_sha256=[0-9a-f]\{64\} commit=$commit dirty=0 job=5' && grep -q '^CONTAINER exec' logs/real.log"
check "the image's SHA-256 is cached next to it" bash -c "[[ -f containers/img.sif.sha256 ]] && sha256sum -c --quiet <(sed 's| | |' containers/img.sif.sha256 | sed 's|  |  containers/|')"
check "pre_run's CLEANUP is removed after the run" bash -c "! ls -d logs/.extra.* > /dev/null 2>&1"
check "an existing log is never overwritten" bash -c "! SLURM_JOB_ID=5 RUN_VENDOR=amd '$R' --gpu 2 --log real img true 2>/dev/null"
echo b >> a.txt
SLURM_JOB_ID=5 RUN_VENDOR=amd "$R" --gpu 0 --log dirty img true > /dev/null 2>&1
check "uncommitted changes are recorded as dirty" bash -c "head -1 logs/dirty.log | grep -q 'dirty=1' && grep -q 'PROJ_GIT_DIRTY=1' logs/dirty.log"
check "a missing image is refused" bash -c "! SLURM_JOB_ID=5 RUN_VENDOR=amd '$R' --print --gpu 0 --log t11 nope true 2>/dev/null"

echo '[[ -n ${TEST_PWD:-} ]] && CONTAINER_PWD=$TEST_PWD' >> containers/run.conf
git -c user.email=t@t -c user.name=t commit -qam pwd
out=$(SLURM_JOB_ID=5 RUN_VENDOR=amd TEST_PWD=/repo "$R" --print --gpu 0 --log t12 img true)
check "CONTAINER_PWD sets the starting folder inside the container" bash -c "[[ '$out' == *'--pwd /repo $P/containers/img.sif true '* ]]"

if (( fails )); then echo "$fails check(s) failed"; exit 1; fi
echo "all checks passed"
