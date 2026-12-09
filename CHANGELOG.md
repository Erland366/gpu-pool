# Changelog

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
