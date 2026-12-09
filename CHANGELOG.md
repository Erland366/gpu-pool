# Changelog

## v1.0.1 (2026-12-09)

Header comment shortened; usage text unchanged.

## v1.0.0 (2026-12-09)

First release as its own repository. `pool.sh` is identical to the copies in use in wm_vendor_mismatch,
crossmismatchbench and the `gpu-job-pool` skill: queue with `ok:`/`done:`/path dependencies, GPU-group runners,
heartbeats and orphan recovery (`requeue --dead`), `watch`, `requeue`, `remove`, `stop`/`unstop`. Adds
`install.sh` (pinned copies with a version file) and `tests/selftest.sh`.
