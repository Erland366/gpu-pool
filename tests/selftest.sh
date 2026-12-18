#!/bin/bash
# Self-test for pool.sh: CPU only, no GPU, no Slurm. Runs a real runner on a fake GPU list in a temporary folder.
#   bash tests/selftest.sh        (about 1 minute: the runner polls every 20 s when idle)
set -uo pipefail
here=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d)
cleanup() {  # stop every runner this test started before deleting their folders, so none is left behind
  local f; for f in $(find "$work" -name '*.txt' -path '*/.pool/*' 2>/dev/null); do touch "${f%.txt}.stop"; done
  for _ in $(seq 1 30); do pgrep -f "pool.sh run" | while read -r p; do [[ $(readlink /proc/$p/cwd 2>/dev/null) == "$work"* ]] && echo x; done | grep -q x || break; sleep 1; done
  rm -rf "$work"
}
trap cleanup EXIT
export POOL_SCAN_ROOT="$work"   # node-wide runner check: only this test's runners count, not real ones on the node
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
check "job output goes to its time-stamped log, and pool.sh log finds it" bash -c "ls .pool/logs/a_*Z.log > /dev/null && [[ \$($P log a) == .pool/logs/a_*Z.log ]]"
check "events record start and end" grep -q "end b exit 3" .pool/main.events

check "remove refuses a job that has run" bash -c "! $P remove a > /dev/null"
check "remove drops a job that has not run" bash -c "$P remove big > /dev/null && ! $P status | grep -q '^big '"
$P submit -g 1 fixb 'true' > /dev/null  # not needed by the checks below; keeps the runner's queue non-empty
sed -i 's/^b 1 - exit 3$/b 1 - true/' .pool/main.txt   # "fix" b, then requeue it
check "requeue keeps the old log and resets b" bash -c "$P requeue b > /dev/null && ls .pool/logs/b_*Z.log > /dev/null && [[ ! -d .pool/main.claims/b ]]"
for _ in $(seq 1 60); do [[ -f .pool/main.claims/c/exit ]] && break; sleep 1; done
check "after b succeeds, c runs" test -f c_ran -a "$(state c)" = "done exit 0"

$P stop > /dev/null
for _ in $(seq 1 40); do kill -0 $runner 2>/dev/null || break; sleep 1; done
check "runner exits after stop" bash -c "! kill -0 $runner 2>/dev/null"
check "requeue of a job that never ran is refused" bash -c "! $P requeue nosuch > /dev/null"
check "a stopped runner removes its record" bash -c "! ls .pool/runners/*.runner > /dev/null 2>&1"

# start / runners, with a fake rocm-smi on PATH: GPU 5 busy, the others idle
mkdir -p fakebin
cat > fakebin/rocm-smi <<'SMI'
#!/bin/bash
for i in 0 1 2 3 4 5 6 7; do u=0; [[ $i == 5 ]] && u=87
  printf 'GPU[%s]\t\t: GPU use (%%): %s\n' $i $u; printf 'GPU[%s]\t\t: GPU Memory Allocated (VRAM%%): %s\n' $i $u; done
SMI
chmod +x fakebin/rocm-smi
export PATH="$work/fakebin:$PATH"
$P unstop > /dev/null
check "start refuses while the stop file is present" bash -c "$P stop > /dev/null; ! $P start 7 > /dev/null; $P unstop > /dev/null"
check "start brings up a registered runner" bash -c "HB_EVERY=1 $P start 6,7 | grep -q 'runner started on .* GPUs 6,7 pool main'"
check "runners lists it" bash -c "$P runners | grep -q 'GPUs 6,7 '"
check "start refuses a GPU a live runner holds" bash -c "$P start 7 | grep -q 'held by runner'"
check "start refuses a busy GPU" bash -c "$P start 5 | grep -q 'GPU(s) 5 busy'"
check "start --force skips the checks" bash -c "HB_EVERY=1 $P start 5 big --force | grep -q 'runner started'"
check "runners filters by pool" bash -c "[[ \$($P runners big | grep -c GPUs) == 1 ]]"
check "start --node with this host's name runs here" bash -c "HB_EVERY=1 $P start 3 --node $(hostname -s) | grep -q 'runner started on'"
$P submit -g 2 viastart 'echo "$CUDA_VISIBLE_DEVICES" > out_viastart' > /dev/null
for _ in $(seq 1 40); do [[ -f .pool/main.claims/viastart/exit ]] && break; sleep 1; done
check "a started runner runs jobs on its GPUs" test "$(cat out_viastart 2>/dev/null)" = "6,7"
$P stop > /dev/null; $P stop big > /dev/null
for _ in $(seq 1 40); do ls .pool/runners/*.runner > /dev/null 2>&1 || break; sleep 1; done
check "stop ends started runners and removes their records" bash -c "! ls .pool/runners/*.runner > /dev/null 2>&1"
check "runners says none" bash -c "$P runners | grep -q 'no runners'"

# --share: one runner on GPUs 0,1,2 hands each job exactly its GPU count, side by side
J='echo "$CUDA_VISIBLE_DEVICES $POOL_GPUS" > sh_$POOL_JOB; date +%s.%N > sh_$POOL_JOB.start; sleep SECS; date +%s.%N > sh_$POOL_JOB.end'
$P submit -p sh -g 1 s1 "${J/SECS/6}" > /dev/null
$P submit -p sh -g 1 s2 "${J/SECS/6}" > /dev/null
$P submit -p sh -g 2 s3 "${J/SECS/1}" > /dev/null
$P submit -p sh -g 1 s4 "${J/SECS/4}" > /dev/null
$P submit -p sh -g 4 s5 'true' > /dev/null
HB_EVERY=1 $P run 0,1,2 sh --share > sh_runner.log 2>&1 &
shr=$!
sleep 2
check "runners shows the shared runner" bash -c "$P runners sh | grep -q 'GPUs 0,1,2 *shared'"
for _ in $(seq 1 60); do [[ -f .pool/sh.claims/s3/exit ]] && break; sleep 1; done
g1=$(cut -d' ' -f1 sh_s1 2>/dev/null) g2=$(cut -d' ' -f1 sh_s2 2>/dev/null) g4=$(cut -d' ' -f1 sh_s4 2>/dev/null)
check "three 1-GPU jobs got one GPU each, all different" bash -c \
  "[[ -n '$g1' && -n '$g2' && -n '$g4' ]] && [[ \$(printf '%s\n' $g1 $g2 $g4 | sort -u | wc -l) == 3 ]] && [[ '$(cut -d' ' -f2 sh_s1)' == 1 ]]"
check "they ran side by side" python3 -c "
r=lambda f: float(open(f).read())
assert r('sh_s2.start') < r('sh_s1.end') and r('sh_s4.start') < r('sh_s1.end') and r('sh_s4.start') < r('sh_s2.end')"
check "the 2-GPU job got two GPUs, only once two were free" python3 -c "
r=lambda f: float(open(f).read())
g, n = open('sh_s3').read().split()
assert n == '2' and len(g.split(',')) == 2 and len(set(g.split(','))) == 2
assert r('sh_s3.start') >= min(r('sh_s1.end'), r('sh_s2.end'), r('sh_s4.end'))"
check "a job needing more GPUs than the runner has stays queued" bash -c "[[ \$($P status sh | awk '\$1 == \"s5\" {print \$3}') == queued ]]"
check "every finished job has its exit and ok records" bash -c "for j in s1 s2 s3 s4; do [[ \$(cat .pool/sh.claims/\$j/exit) == 0 && -f .pool/sh.ok/\$j ]] || exit 1; done"
$P stop sh > /dev/null
for _ in $(seq 1 30); do kill -0 $shr 2>/dev/null || break; sleep 1; done
check "the shared runner exits after stop and removes its record" bash -c "! kill -0 $shr 2>/dev/null && ! ls .pool/runners/sh__* > /dev/null 2>&1"

# named options, shared by default, --whole
$P unstop --pool kw > /dev/null
$P submit --pool kw --name k1 --gpus 1 -- 'echo "$CUDA_VISIBLE_DEVICES" > kw_k1' > /dev/null
$P submit --pool kw --name k2 --gpus 1 --after ok:k1 -- 'echo "$CUDA_VISIBLE_DEVICES" > kw_k2' > /dev/null
check "submit with --name --gpus --after --pool, and status --pool" bash -c \
  "$P status --pool kw | grep -q '^k1 .*queued' && $P status --pool kw | grep -q '^k2 .*waiting for ok:k1'"
HB_EVERY=1 $P start --gpus 2,3 --pool kw > /dev/null
check "a runner started without flags is shared" bash -c "$P runners --pool kw | grep -q 'GPUs 2,3 *shared'"
for _ in $(seq 1 60); do [[ -f .pool/kw.claims/k2/exit ]] && break; sleep 1; done
check "a 1-GPU job on a shared runner gets exactly one GPU" bash -c "[[ \$(cat kw_k1) =~ ^[23]$ && \$(cat kw_k2) =~ ^[23]$ ]]"
$P stop --pool kw > /dev/null
for _ in $(seq 1 30); do $P runners --pool kw | grep -q 'no runners' && break; sleep 1; done
$P unstop --pool kw > /dev/null
$P submit --pool kw --name k3 --gpus 1 -- 'echo "$CUDA_VISIBLE_DEVICES $POOL_GPUS" > kw_k3' > /dev/null
HB_EVERY=1 $P start --gpus 2,3 --pool kw --whole > /dev/null
check "--whole runners say so" bash -c "$P runners --pool kw | grep -q 'GPUs 2,3 *whole'"
for _ in $(seq 1 60); do [[ -f .pool/kw.claims/k3/exit ]] && break; sleep 1; done
check "a --whole runner gives a 1-GPU job all its GPUs" bash -c "[[ \$(cat kw_k3) == '2,3 2' ]]"
$P stop --pool kw > /dev/null
for _ in $(seq 1 30); do $P runners --pool kw | grep -q 'no runners' && break; sleep 1; done
check "and stops on stop --pool" bash -c "$P runners --pool kw | grep -q 'no runners'"

check "after a requeue and rerun, b has two logs and pool.sh log names the newer" bash -c \
  "[[ \$(ls .pool/logs/b_*Z.log | wc -l) == 2 && \$($P log b) == \$(ls .pool/logs/b_*Z.log | sort | tail -1) ]]"

$P submit --pool wf --name boom -- 'echo boom-line; exit 2' > /dev/null
HB_EVERY=1 $P run 0 wf > wf_runner.log 2>&1 &
wfr=$!
out=$($P watch 60 --pool wf)
check "watch reports a failed job with the last lines of its time-stamped log" bash -c "[[ '$out' == *'FAILED boom (exit 2)'*'.pool/logs/boom_'*'Z.log'*'boom-line'* ]]"
$P stop --pool wf > /dev/null
for _ in $(seq 1 30); do kill -0 $wfr 2>/dev/null || break; sleep 1; done

# --slots: at most N jobs at once, CPU-only ones included
T='date +%s.%N > sl_$POOL_JOB.start; sleep 3; date +%s.%N > sl_$POOL_JOB.end'
for j in c1 c2 c3 c4; do $P submit --pool sl --name $j --gpus 0 -- "$T" > /dev/null; done
HB_EVERY=1 $P run 0 sl --slots 2 > sl_runner.log 2>&1 &
slr=$!
for _ in $(seq 1 60); do [[ -f .pool/sl.claims/c4/exit ]] && break; sleep 1; done
check "--slots 2: all four CPU-only jobs ran, never more than two at once" python3 -c "
import glob
iv=[(float(open(f'sl_{j}.start').read()), float(open(f'sl_{j}.end').read())) for j in ('c1','c2','c3','c4')]
peak=max(sum(1 for a,b in iv if a <= t < b) for t,_ in iv)
assert peak == 2, peak"
check "runners shows the slot limit" bash -c "$P runners --pool sl | grep -q 'shared,slots=2'"
$P stop --pool sl > /dev/null
for _ in $(seq 1 30); do kill -0 $slr 2>/dev/null || break; sleep 1; done

# --exclusive: runs alone on its runner; later jobs wait for it
E='date +%s.%N > ex_$POOL_JOB.start; sleep SECS; date +%s.%N > ex_$POOL_JOB.end'
$P submit --pool ex --name e1 --gpus 1 -- "${E/SECS/4}" > /dev/null
$P submit --pool ex --name x --gpus 1 --exclusive -- "${E/SECS/2}" > /dev/null
$P submit --pool ex --name e2 --gpus 1 -- "${E/SECS/1}" > /dev/null
check "status marks the exclusive job" bash -c "$P status --pool ex | grep -q '^x .*gpus>=1,excl'"
HB_EVERY=1 $P run 0,1 ex > ex_runner.log 2>&1 &
exr=$!
for _ in $(seq 1 60); do [[ -f .pool/ex.claims/e2/exit ]] && break; sleep 1; done
check "the exclusive job waited for the running one, and the next job waited for it (nothing ran beside it)" python3 -c "
r=lambda f: float(open(f).read())
assert r('ex_x.start') >= r('ex_e1.end'), 'x started before e1 ended'
assert r('ex_e2.start') >= r('ex_x.end'), 'e2 started before x ended'"
$P stop --pool ex > /dev/null
for _ in $(seq 1 30); do kill -0 $exr 2>/dev/null || break; sleep 1; done

# start: a runner of ANOTHER project on the node also holds its GPUs
mkdir -p "$work/proj/other" && (cd "$work/proj/other" && HB_EVERY=1 $P start --gpus 4 --pool o > /dev/null)
out=$($P start --gpus 4 --pool q 2>&1)
check "start refuses a GPU held by another project's runner, naming it" bash -c "[[ '$out' == *'GPU 4 is held by another runner'*'proj/other'* ]]"
check "a free GPU still starts" bash -c "HB_EVERY=1 $P start --gpus 3 --pool q | grep -q 'runner started'"
$P stop --pool q > /dev/null; (cd "$work/proj/other" && $P stop --pool o > /dev/null)
for _ in $(seq 1 40); do
  $P runners --pool q | grep -q 'no runners' && (cd "$work/proj/other" && $P runners --pool o) | grep -q 'no runners' && break; sleep 1
done

# submit: dependency mistakes
$P submit --pool da --name jA --gpus 0 -- 'true' > /dev/null
out=$($P submit --pool db --name jB --gpus 0 --after ok:jA -- 'true' 2>&1); code=$?
printf '%s\n' "$out" > dep_err.txt
check "submit refuses ok:NAME when NAME is only in another pool" bash -c "[[ $code != 0 ]] && grep -qF 'job jA is in pool(s) da, not in pool db' dep_err.txt && ! $P status --pool db | grep -q '^jB '"
out=$($P submit --pool da --name jC --gpus 0 --after jA -- 'true' 2>&1); code=$?
check "submit refuses a bare --after NAME that is a job: did you mean ok:NAME?" bash -c "[[ $code != 0 && '$out' == *'did you mean ok:jA'* ]]"
out=$($P submit --pool da --name jD --gpus 0 --after ok:later -- 'true' 2>&1); code=$?
check "a dependency not submitted yet only warns, and the job is queued" bash -c "[[ $code == 0 && '$out' == *'no job later in pool da yet'* ]] && $P status --pool da | grep -q '^jD '"
touch somefile
check "a real file dependency is accepted silently" bash -c "[[ -z \$($P submit --pool da --name jE --gpus 0 --after somefile -- 'true' 2>&1 | grep -v '^submitted') ]]"

# a runner whose queue disappears exits instead of polling for ever
mkdir -p "$work/gone" && (cd "$work/gone" && HB_EVERY=1 $P start --gpus 2 --pool g > /dev/null)
gp=$(cd "$work/gone" && $P runners --pool g | awk '{print $8}')
rm -rf "$work/gone/.pool"
for _ in $(seq 1 30); do kill -0 "$gp" 2>/dev/null || break; sleep 1; done
check "a runner exits when its queue folder is deleted" bash -c "[[ -n '$gp' ]] && ! kill -0 '$gp' 2>/dev/null"

if (( fails )); then echo "$fails check(s) failed; runner log:"; cat runner.log; exit 1; fi
echo "all checks passed"
