# gpu-pool

Three bash scripts that make GPU work look the same in every project: `pool.sh`, a job queue; `run.sh`, a
container launcher for Apptainer/Singularity images on AMD and NVIDIA nodes; and `build.sh`, which builds those
images. Each project keeps its own image recipes (`containers/*.def`) and settings (`containers/run.conf`); only
the commands are shared.

## pool.sh: the job queue

A GPU job queue made of one bash script and a few text files. You submit jobs; runners on the GPU node take them
in order and keep going after you log out. No daemon, no database: the queue is plain files under `.pool/` in your
project, so runners on several nodes of a shared filesystem can share it, and a job is never taken twice (a claim
is an atomic `mkdir`). Works with Slurm or without, on NVIDIA (`CUDA_VISIBLE_DEVICES`) and AMD
(`HIP_VISIBLE_DEVICES`).

## Install into a project (a pinned copy)

```bash
git clone https://github.com/Erland366/gpu-pool ~/gpu-pool
# behind an HTTP proxy that needs it passed explicitly (e.g. a cluster whose ~/.gitconfig names a stale proxy):
#   git -c http.proxy="${https_proxy:-$HTTPS_PROXY}" -c http.proxyAuthMethod=basic clone https://github.com/Erland366/gpu-pool ~/gpu-pool
# or over SSH: git clone git@github.com:Erland366/gpu-pool.git ~/gpu-pool
~/gpu-pool/install.sh path/to/project          # writes tools/{pool,run,build}.sh and tools/gpu-pool.version
cd path/to/project && git add tools .gitignore && git commit -m "Add gpu-pool"
```

Each project keeps its own copies, plus `gpu-pool.version` naming the gpu-pool commit they came from, committed with
the project. So an update reaches one project at a time, never a queue running elsewhere, and a project's history
records which version ran its jobs.

**Update:** `git -C ~/gpu-pool pull && ~/gpu-pool/install.sh path/to/project`, then commit. The new file replaces
the old one by rename, so runners already running keep the old version safely; they use the new one after a
restart (`pool.sh stop`, then start them again). `install.sh` refuses to overwrite a copy with local edits
(`--force` to overwrite) and refuses to run from a gpu-pool checkout with uncommitted changes.

**Project settings** (optional) go in `.pool/config.sh`, which is not committed:

```bash
SETUP="source env.sh"     # run in each job's shell before its command (conda env, modules, exports)
LOG_DIR=.pool/logs        # where each job's log, NAME_<UTC time>.log, goes
STALL=2400                # seconds of log silence that `watch` reports as a stall
HB_STALE=180              # seconds without a heartbeat after which a claimed job counts as orphaned
```

## Use it (from the project root)

```bash
# 1. start a runner that owns some GPUs (on the GPU node itself, or add --node NODE to start it there over ssh).
#    It is SHARED: jobs run side by side, each on exactly the GPUs it asked for. start detaches the runner, picks
#    its log name, and refuses GPUs held by any of your runners on the node (whatever its project or pool.sh
#    version) or that rocm-smi / nvidia-smi shows busy.
bash tools/pool.sh start --gpus 0,1,2,3
bash tools/pool.sh start --gpus 4,5,6,7 --pool serve --slots 5    # at most 5 jobs at once (CPU-only ones included)
bash tools/pool.sh runners         # live runners: node, pool, GPUs, shared/whole, pid, since

# 2. submit jobs. --gpus N = HOW MANY GPUs THE JOB GETS (default 1). The job finds them in $CUDA_VISIBLE_DEVICES
#    (= $HIP_VISIBLE_DEVICES); never write GPU numbers into the command. A job that spreads over several GPUs
#    must ask for all of them.
bash tools/pool.sh submit --name smoke  --gpus 1 -- 'python train.py --lr 1e-5 --max-steps 5'
bash tools/pool.sh submit --name lr1e-5 --gpus 2 --after ok:smoke -- 'torchrun --nproc-per-node 2 train.py --lr 1e-5'
bash tools/pool.sh submit --name lr2e-5 --gpus 2 --after ok:smoke -- 'torchrun --nproc-per-node 2 train.py --lr 2e-5'
bash tools/pool.sh submit --name plot   --gpus 0 --after ok:lr1e-5,ok:lr2e-5 -- 'python plot.py'
bash tools/pool.sh submit --name timing --gpus 1 --exclusive -- 'python bench.py'   # runs alone on its runner

# 3. check
bash tools/pool.sh status          # queued / waiting / blocked / RUNNING / ORPHANED / done exit N
bash tools/pool.sh watch 600       # returns at a failure, a stalled log, all done, or after 600 s
tail -f "$(bash tools/pool.sh log lr1e-5)"   # each run of a job has its own .pool/logs/NAME_<UTC time>.log
cat .pool/main.events              # every start and end with its node and GPUs

# 4. fix things
bash tools/pool.sh requeue lr2e-5          # run a finished or failed job again (old log kept)
bash tools/pool.sh requeue --dead lr2e-5   # free a job left ORPHANED when its allocation ended
bash tools/pool.sh remove plot             # drop a job that has not started
bash tools/pool.sh stop                    # runners take no new job and exit once their jobs end; `unstop` to undo
```

Every command takes `--pool NAME` to use another queue (default `main`), e.g. a separate queue for big jobs.
`bash tools/pool.sh` with no arguments prints the full reference. Older forms still work: `start 0,1,2,3 [POOL]`,
`submit -g 2 -a ok:smoke [-p POOL] NAME 'COMMAND'`, `status POOL`.

## Things to know

- **Dependencies stay inside one pool.** `ok:NAME` and `done:NAME` look only in the job's own pool; `submit` refuses
  one that names a job found only in another pool, and a bare `--after NAME` that names a job rather than a file
  ("did you mean ok:NAME?"). To chain across pools, wait for a file the other job writes (`--after PATH`).

- **Dependencies:** `ok:NAME` waits for NAME to succeed (if it fails, the job is `blocked` until NAME is requeued
  and succeeds); `done:NAME` waits for NAME to finish either way; a path or glob waits for that file. A short smoke
  job with the real jobs on `ok:smoke` catches a typo in minutes instead of overnight.
- **Start runners with `pool.sh start`, not srun.** It detaches the runner with `setsid` (with `--node`, over
  ssh on that node), so it keeps going after you log out. A runner started under `srun` dies when that step ends.
  A runner is not stopped by Slurm when your allocation ends unless it runs inside the job, so stop runners with
  `pool.sh stop` before an allocation runs out. (`pool.sh run GPU_LIST` is the runner loop
  itself, for starting by hand.)
- **When an allocation ends**, its running jobs stay claimed with no exit code; `status` shows them `ORPHANED`
  once their heartbeat is older than `HB_STALE`. Start runners on a new allocation, then `requeue --dead NAME`
  (check the job copes with its half-written outputs). Stop runners with `pool.sh stop`, never `kill`.
- **Shared runners (the default) and whole runners.** A shared runner hands each job exactly its `--gpus` count of
  free GPUs and runs jobs side by side; a finished job's GPUs go back to the free set, and no GPU is ever given to
  two jobs. It starts the first queued job that fits the free GPUs, so smaller jobs may start before a larger one
  still waiting for enough GPUs; give a large job its own `--pool` if it must not wait. `start ... --whole` gives the
  older behaviour: one job at a time, holding all the runner's GPUs.
- **CPU-only jobs** (`--gpus 0`) always fit, so on a shared runner they would all start at once; `start --slots N`
  caps how many jobs the runner runs at a time.
- **Exclusive jobs** (`submit --exclusive`) start only when nothing else runs on their runner, and nothing else starts
  there until they end; while one waits, the runner starts no new job, so it is not passed over. This governs one
  runner only: other runners, pools and processes on the node carry on, so a job that needs the whole node quiet
  (timing) should still check that itself (e.g. every GPU idle in rocm-smi / nvidia-smi before and after).
- **Commands are one line.** Put longer work in a script and submit `bash jobs/my_run.sh`.
- **Moving to another node** on the same filesystem: start runners there; the queue carries over.
- **Shared accounts:** keep the pool inside your own project folder, and check `nvidia-smi` / `rocm-smi` before
  starting runners on GPUs someone else may be using.

## run.sh: the container launcher

```bash
tools/run.sh --gpu N --log NAME --image IMAGE -- COMMAND [ARGS...]
tools/run.sh --print ...                                   # show the container command, run nothing
tools/run.sh --clean ...                                   # refuse to run with uncommitted changes
```

Runs COMMAND in `containers/IMAGE.sif` (one of the project's own images) on one GPU, the same way on AMD and
NVIDIA nodes. The older form without `--image`/`--` (`run.sh --gpu N --log NAME IMAGE COMMAND`) still works.

- **Vendor** detected (`/dev/kfd` = AMD, `nvidia-smi` = NVIDIA). AMD: `HIP_VISIBLE_DEVICES=N`, N the node's GPU
  index. NVIDIA: `--nv`, N indexes the allocation's `CUDA_VISIBLE_DEVICES`, resolved to the GPU's UUID.
- **Clean environment** (`--cleanenv`): only the GPU variable, the project's `ENV` list (default
  `HF_HUB_OFFLINE=1`) and the provenance variables reach the command.
- **Runs right here**, on the node you are on (no srun). If `$SLURM_JOB_ID` is set, the log records it.
- **A log per run, never overwritten**: `logs/NAME_<UTC time>.log` (e.g. `logs/fox_20261209T171530Z.log`; the
  path is printed when the run starts, so reusing a NAME is fine), whose first line records date, node, vendor, GPU and device,
  image and its SHA-256 (cached in `IMAGE.sif.sha256`, computed once), git commit, dirty flag and Slurm job.
  The commit and dirty flag also reach the command as `${GIT_ENV_PREFIX}_GIT_COMMIT` / `_GIT_DIRTY`.
- **Private HOME and /tmp** per run if the project asks (default on NVIDIA, off on AMD).
- On NVIDIA the log also records the GPU's name, UUID and driver version, and a **faulty GPU is refused before the
  run starts**: every `nvidia-smi` call has a time limit (`RUN_SMI_TIMEOUT`, 30 s), and a GPU whose temperature,
  compute mode or performance state reads as an error (`ERR!`, `Unknown Error`, `GPU is lost`) stops the run with a
  message naming the node, so the job can be resubmitted with `sbatch --exclude=NODE`.
- **Code copied without `.git`** (shipped as files) works too: the commit and dirty flag come from `RUN_GIT_COMMIT`
  and `RUN_GIT_DIRTY`, recorded as `unknown` when unset (`--clean` then refuses).

**Slurm batch jobs** (e.g. a cluster without a long-lived allocation): the `.sbatch` file holds only the `#SBATCH`
header and the run itself, `tools/run.sh --gpu 0 --log NAME IMAGE command...`; `--gpu 0` is the first GPU of the
job (an index into `$CUDA_VISIBLE_DEVICES`). Keep shell monitoring out of the `.sbatch` file; some clusters'
submit filters reject scripts that look like monitoring.

Project settings go in `containers/run.conf` (bash, committed): image suffix per vendor, the runtime per vendor
(`RUNTIME_AMD`, `RUNTIME_NVIDIA`; pin it so a newly installed runtime never changes a reference run), `--rocm` on or off,
private HOME and /tmp per vendor, the starting folder inside the container (`CONTAINER_PWD`), `ENV`, `BINDS`, `EXTRA_FLAGS`, and a
`pre_run` function for anything else (a per-run cache folder, an image-specific path). `tools/run.sh --help` lists
them all. A project wrapper such as `bin/<project>` usually just turns `SCRIPT ARGS` into
`tools/run.sh --gpu N --log NAME --image IMAGE -- python SCRIPT ARGS`.

In a pool job, use the GPUs the job was given: a `--gpus 1` job runs `tools/run.sh --gpu $CUDA_VISIBLE_DEVICES ...`;
a job with more GPUs hands `$CUDA_VISIBLE_DEVICES` to something that spreads work over them (one run.sh call per
GPU). run.sh itself runs one command on one GPU.

## build.sh: the image builder

```bash
tools/build.sh --image NAME [--image NAME2 ...]   # containers/NAME.def -> containers/NAME.sif, in the order given
tools/build.sh --force --image NAME               # replace an existing image (refused otherwise)
tools/build.sh --print --image NAME               # show recipe, image and build command; build nothing
```

On every project the same steps: `--fakeroot` with temporary files in RAM (`/dev/shm`, else node-local `/tmp`;
`--fakeroot` cannot use NFS for them), a `.partial` file renamed only when the build succeeds, then
`NAME.sif.sha256` (what run.sh records), `NAME.sif.build.txt` (date, node, runtime, recipe and its SHA-256, build
arguments, commit, dirty flag), the installed package list as `containers/NAME.frozen.txt` if the image holds one
(`FROZEN_PATH`, default `/opt/locks/frozen.txt`; commit it), and a log in `logs/build_NAME_<time>.log`. The vendor
suffixes of run.conf apply here too. A `pre_build` function in run.conf may point a name at another recipe (`DEF`),
image (`SIF`) or package list (`FROZEN_PATH`) and add `BUILD_ARGS` such as `--build-arg CUDA_TAG=cu126`.
**Private `/tmp` (default):** the recipe gets its own empty `/tmp`, a folder in the build's scratch space that is
deleted afterwards. A `--fakeroot` build would otherwise show it the node's `/tmp`, so an image could depend on, or
pick up, whatever lies there. `BUILD_PRIVATE_TMP=0` in run.conf gives the old behaviour (`BUILD_EMPTY_TMP` is the
earlier name of this setting).

## Test

`bash tests/selftest.sh` runs a real runner on a fake GPU list in a temporary folder (CPU only, about 80 s).
`bash tests/run_selftest.sh` checks run.sh's commands with fake apptainer and nvidia-smi (a few seconds).
`bash tests/build_selftest.sh` checks build.sh with a fake apptainer (a few seconds).
