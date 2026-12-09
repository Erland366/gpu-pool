#!/bin/bash
# Self-test for pool.sh: CPU only, no GPU, no Slurm. Runs a real runner on a fake GPU list in a temporary folder.
#   bash tests/selftest.sh        (about 1 minute: the runner polls every 20 s when idle)
set -uo pipefail
here=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d); trap 'touch "$work/.pool/main.stop" 2>/dev/null; rm -rf "$work"' EXIT
cd "$work"
P="bash $here/pool.sh"
fails=0
check() {  # description, then a command that must succeed
  local what=$1; shift
  if "$@"; then echo "ok   $what"; else echo "FAIL $what"; fails=$((fails + 1)); fi
}
state() { $P status | awk -v n="$1" '$1 == n {$1=""; $2=""; sub(/^ +/, ""); print}'; }

$P submit a 'echo "$CUDA_VISIBLE_DEVICES $HIP_VISIBLE_DEVICES $POOL_GPUS $POOL_JOB" > out_a' > /dev/null
$P submit b 'exit 3' > /dev/null
$P submit -a ok:b c 'touch c_ran' > /dev/null
$P submit -a ok:a d 'touch d_ran' > /dev/null
$P submit -g 2 big 'touch big_ran' > /dev/null
check "duplicate name is refused" bash -c "! $P submit a 'true' > /dev/null"
check "multi-line command is refused" bash -c "! $P submit m \$'echo 1\necho 2' > /dev/null"
check "bad -g is refused" bash -c "! $P submit -g x bad 'true' > /dev/null"
check "before a runner: a is queued, d waits for a" \
  test "$(state a)" = queued -a "$(state d)" = "waiting for ok:a"

HB_EVERY=1 $P run 7 main > runner.log 2>&1 &
runner=$!
for _ in $(seq 1 60); do
  [[ -f .pool/main.claims/a/exit && -f .pool/main.claims/b/exit && -f .pool/main.claims/d/exit ]] && break
  sleep 1
done
check "job sees its GPU list, count and name" test "$(cat out_a 2>/dev/null)" = "7 7 1 a"
check "a done exit 0, with an ok record" test "$(state a)" = "done exit 0" -a -f .pool/main.ok/a
check "b done exit 3, no ok record" test "$(state b)" = "done exit 3" -a ! -f .pool/main.ok/b
check "d ran after a" test -f d_ran -a "$(state d)" = "done exit 0"
check "c is blocked by b's failure and did not run" bash -c "[[ '$(state c)' == blocked* && ! -f c_ran ]]"
check "a 2-GPU job is not taken by a 1-GPU runner" test "$(state big)" = queued -a ! -f big_ran
check "job output goes to its log" test -f .pool/logs/a.log
check "events record start and end" grep -q "end b exit 3" .pool/main.events

check "remove refuses a job that has run" bash -c "! $P remove a > /dev/null"
check "remove drops a job that has not run" bash -c "$P remove big > /dev/null && ! $P status | grep -q '^big '"
$P submit -g 1 fixb 'true' > /dev/null  # not needed by the checks below; keeps the runner's queue non-empty
sed -i 's/^b 1 - exit 3$/b 1 - true/' .pool/main.txt   # "fix" b, then requeue it
check "requeue keeps the old log and resets b" bash -c "$P requeue b > /dev/null && ls .pool/logs/b.*.log > /dev/null && [[ ! -d .pool/main.claims/b ]]"
for _ in $(seq 1 60); do [[ -f .pool/main.claims/c/exit ]] && break; sleep 1; done
check "after b succeeds, c runs" test -f c_ran -a "$(state c)" = "done exit 0"

$P stop > /dev/null
for _ in $(seq 1 40); do kill -0 $runner 2>/dev/null || break; sleep 1; done
check "runner exits after stop" bash -c "! kill -0 $runner 2>/dev/null"
check "requeue of a job that never ran is refused" bash -c "! $P requeue nosuch > /dev/null"

if (( fails )); then echo "$fails check(s) failed; runner log:"; cat runner.log; exit 1; fi
echo "all checks passed"
