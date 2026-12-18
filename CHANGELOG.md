# Changelog

## v2.5.1 (2026-12-18)

- Readable help: `gpu-pool --help` (or no arguments) is a short overview of the commands with examples;
  `gpu-pool <command> --help` / `gpu-pool help <command>` explains one command; `gpu-pool help all` is the full
  reference. `gpu-run --help` and `gpu-build --help` are short too (`--help-all` for the full text). Each tool's help
  uses the name it was called by (gpu-pool / pool.sh). An unknown command is an error with the overview.

## v2.5.0 (2026-12-18)

- **Installable as a uv tool** (`uv tool install ...`): commands `gpu-pool`, `gpu-run`, `gpu-build`, the same tools as
  `pool.sh`, `run.sh`, `build.sh`, which the package ships unchanged in form.
- **One queue for every project**: `gpu-pool` keeps its queue in `$GPU_POOL_HOME` (default `~/.gpu-pool`); a job runs
  in the folder it was submitted from, and a file dependency is stored as a full path. Project copies
  (`tools/pool.sh`, queue in `.pool/`) behave as before.
- `run.sh` writes the gpu-pool version into every log (`gpu_pool=...`); outside git, `gpu-run` takes the current
  folder as the project.
- `pool.sh start --node` passes the queue folder over ssh.

## v2.4.0 (2026-12-18)

Found in a check of all queues on one node (three projects' runners shared it):
- `pool.sh start` refuses GPUs held by ANY of your `pool.sh run` processes on the node, whatever the project or
  pool.sh version (it used to see only runners of its own project, so two projects could both own a GPU).
- `pool.sh submit` refuses `ok:/done:NAME` when NAME is a job only in another pool (it would wait for ever: deps look
  in the job's own pool), and a bare `--after NAME` that is a job, not a file ("did you mean ok:NAME?"). A dependency
  not submitted yet only warns.
- A runner whose queue file disappears exits instead of polling for ever.

## v2.3.1 (2026-12-14)

- `install.sh` also adds `/containers/*.sif.partial` (an unfinished build) and `/containers/*.sif.build.txt` (the
  per-image build record, local to that image file like the `.sif` and its `.sha256`) to the project's `.gitignore`.

## v2.3.0 (2026-12-10)

- `build.sh` gives every build's recipe its own empty `/tmp` by default (`BUILD_PRIVATE_TMP=1`; `0` = the node's
  `/tmp`, as before). Replaces v2.2.0's opt-in `BUILD_EMPTY_TMP`, which still works. Checked with two real builds on
  an MI210 node: wm_vendor_mismatch `base` and triton_ai_compiler `agent-rocm` (57 min) both build; no scratch left.
- README: how to clone gpu-pool behind a proxy that must be passed to git, or over SSH.

## v2.2.0 (2026-12-10)

- `pool.sh start --slots N`: a shared runner runs at most N jobs at once (CPU-only `--gpus 0` jobs otherwise all start
  together).
- `pool.sh submit --exclusive`: the job starts only on an empty runner and nothing else starts there until it ends;
  while it waits the runner starts no new job. Stored as `N!` in the queue file, so an older pool.sh skips it rather
  than running it unprotected. Governs one runner only.
- `build.sh`: `BUILD_EMPTY_TMP=1` in run.conf binds an empty folder at `/tmp` during the build (checked with a real
  Apptainer 1.5.3 build: the recipe saw 32 host files in /tmp without it, 0 with it).

## v2.1.0 (2026-12-09)

- Each run of a queued job writes its own `LOG_DIR/NAME_<UTC time>.log`, recorded in `.pool/POOL.claims/NAME/log`;
  `pool.sh log NAME` prints the path. `watch` reads the recorded log; `requeue` no longer renames logs (a log from
  an older pool.sh, `NAME.log`, is kept aside as `NAME_<time>-old.log`).

## v2.0.1 (2026-12-09)

- `run.sh` on NVIDIA: a failing `nvidia-smi` (e.g. exit 6, "No devices were found") now stops the run with its exit
  code, output and node, instead of exiting silently (seen on the A100 cluster: jobs ended in 1 s with code 6 and no
  message).

## v2.0.0 (2026-12-09)

- **Runners are shared by default**: `pool.sh start --gpus LIST` runs jobs side by side, each on exactly its
  `--gpus` count of free GPUs. `--whole` gives the earlier behaviour (one job at a time, all the runner's GPUs).
  Runners already running keep their mode until restarted. A job submitted with fewer GPUs than it spreads over now
  gets only what it asked for: check `--gpus` (default 1) on jobs that use several GPUs.
- Named options everywhere, older forms still accepted: `pool.sh submit --name --gpus --after --pool -- 'CMD'`,
  `pool.sh start --gpus LIST`, `--pool NAME` for every pool.sh command, `run.sh --image IMAGE -- COMMAND`,
  `build.sh --image NAME`.

## v1.9.0 (2026-12-09)

- `run.sh` on NVIDIA refuses a faulty GPU before starting: every `nvidia-smi` call has a time limit
  (`RUN_SMI_TIMEOUT`, default 30 s), and a GPU whose temperature, compute mode or performance state reads as an error
  is refused with the node and GPU named (found on the A100 cluster: a GPU showing ERR! made one job hang for an hour
  and another fail with "no accelerator").

## v1.8.0 (2026-12-09)

- `pool.sh start GPU_LIST --share` (and `run ... --share`): one runner shares its GPUs, giving each job exactly
  its `-g` count of free GPUs and running jobs side by side; a GPU is never given to two jobs, a finished job's GPUs
  return to the free set, and `stop` lets running jobs finish. Without `--share` nothing changes.
- `pool.sh runners` shows whether a runner is whole or shared.

## v1.7.0 (2026-12-09)

- `run.sh` names every log `LOG_DIR/NAME_<UTC time>.log` and prints its path at the start, so a `--log` NAME
  used again gets a new log instead of being refused. Projects that looked for `logs/NAME.log` must look for
  `logs/NAME_*.log` too.

## v1.6.0 (2026-12-09)

- `run.sh --clean`: refuse to run with uncommitted changes.
- `run.sh` records the GPU's name, UUID and driver version on NVIDIA (second log line).
- `run.sh` runs from a copy without `.git`: the project is the folder above `tools/`; commit and dirty flag from
  `RUN_GIT_COMMIT` / `RUN_GIT_DIRTY`, else `unknown`.
- `RUNTIME_AMD` / `RUNTIME_NVIDIA` pin the container runtime per vendor (run.sh and build.sh).
- A run.conf whose last line is a false test no longer stops run.sh or build.sh.

## v1.5.0 (2026-12-09)

- `build.sh`: builds a project's images the same way everywhere (`--fakeroot`, temp in RAM, `.partial` then rename,
  `.sha256`, build record, package list, log); refuses to replace an image without `--force`; `--print`;
  `pre_build` in run.conf for project-specific recipes and build arguments. `tests/build_selftest.sh`; checked with
  a real Apptainer 1.5.3 build on an MI210 node.
- `install.sh` installs `build.sh` too and ignores `/containers/.build-cache/`.

## v1.4.1 (2026-12-09)

- Docs: an ssh session into a node is not adopted into your Slurm job on every cluster (it was not on the
  MI210 cluster); stop runners before the allocation ends. No change in behaviour.

## v1.4.0 (2026-12-09)

- `run.sh` no longer handles Slurm: it runs on the node it is called on, never through srun, and only records
  `$SLURM_JOB_ID` in the log when set. Removed: `SLURM_MODE_AMD`, `SLURM_MODE_NVIDIA`, `JOBID_VAR`, `RUN_JOBID`
  and the cgroup lookup (ssh sessions are not adopted into the job on every cluster). NVIDIA runs still need
  `CUDA_VISIBLE_DEVICES` (the allocation's GPUs).

## v1.3.0 (2026-12-09)

- `run.sh`: `CONTAINER_PWD` setting, the folder the command starts in inside the container (default: the
  project's own path), for images that mount the project elsewhere (e.g. read-only at /repo).

## v1.2.0 (2026-12-09)

- `run.sh`: the container launcher (Apptainer/Singularity, AMD and NVIDIA), with per-project settings in
  `containers/run.conf`, Slurm job detection from the environment or the ssh session's cgroup, image SHA-256 on both
  vendors, and a log that is never overwritten. `tests/run_selftest.sh`.
- `install.sh` installs `pool.sh` and `run.sh` into `tools/` (`--dir` to change) with one `gpu-pool.version`,
  replacing an older `pool.sh.version`.

## v1.1.0 (2026-12-09)

- `pool.sh start GPU_LIST [POOL] [--node NODE] [--force]`: starts a detached runner (log name chosen for you),
  over ssh with `--node`. Refuses GPUs held by a live runner of this node, or busy in rocm-smi / nvidia-smi (above
  5% use or memory), unless `--force`; waits until the runner has registered.
- `pool.sh runners [POOL]`: lists live runners; flags dead ones (no heartbeat for `HB_STALE`).
- Runners register in `.pool/runners/POOL__HOST__PID.runner` with a heartbeat and remove it when they exit.
- The usage text is read from the header comment, however long it is.

## v1.0.1 (2026-12-09)

Header comment shortened; usage text unchanged.

## v1.0.0 (2026-12-09)

First release as its own repository. `pool.sh` is identical to the copies in use in wm_vendor_mismatch,
crossmismatchbench and the `gpu-job-pool` skill: queue with `ok:`/`done:`/path dependencies, GPU-group runners,
heartbeats and orphan recovery (`requeue --dead`), `watch`, `requeue`, `remove`, `stop`/`unstop`. Adds
`install.sh` (pinned copies with a version file) and `tests/selftest.sh`.
