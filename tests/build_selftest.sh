#!/bin/bash
# Self-test for build.sh with a fake apptainer (no real build). bash tests/build_selftest.sh  (a few seconds)
set -uo pipefail
here=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
B="$here/build.sh"
fails=0
check() { local what=$1; shift; if "$@"; then echo "ok   $what"; else echo "FAIL $what"; fails=$((fails + 1)); fi; }
mkdir -p "$work/bin" "$work/proj/containers"
cat > "$work/bin/apptainer" <<'EOF'
#!/bin/bash
echo "$*" >> "$FAKE_CALLS"
case $1 in
  --version) echo "apptainer version fake" ;;
  build) out=${@: -2:1}; [[ ${FAKE_BUILD_EXIT:-0} == 0 ]] && echo "image from ${@: -1}" > "$out"; exit "${FAKE_BUILD_EXIT:-0}" ;;
  exec) shift 3; [[ $1 == test ]] && { [[ -n ${FAKE_FROZEN:-} ]]; exit; }; [[ $1 == cat ]] && echo "pkg==1.0" ;;
esac
EOF
chmod +x "$work/bin/apptainer"
export PATH="$work/bin:$PATH" FAKE_CALLS="$work/calls" RUN_VENDOR=amd BUILD_MIN_TMP_GB=0
cd "$work/proj" && git init -q && echo a > a.txt && git add a.txt && git -c user.email=t@t -c user.name=t commit -qm init
echo "Bootstrap: docker" > containers/one.def; echo "Bootstrap: docker" > containers/one-cuda.def
echo "Bootstrap: docker" > containers/gen-cuda.def

FAKE_FROZEN=1 "$B" one > out.txt 2>&1; code=$?
check "build succeeds" test "$code" = 0
check "it built one.def into one.sif via .partial with --fakeroot" bash -c \
  "grep -qE 'build --fakeroot --force --bind [^ ]*/private-tmp:/tmp $work/proj/containers/one.sif.partial $work/proj/containers/one.def' '$FAKE_CALLS' && [[ -f containers/one.sif && ! -e containers/one.sif.partial ]]"
check "it wrote the SHA-256 run.sh reads" bash -c "(cd containers && sha256sum -c --quiet one.sif.sha256)"
check "it wrote the build record" bash -c "grep -q 'recipe=containers/one.def recipe_sha256=' containers/one.sif.build.txt && grep -q 'dirty=0' containers/one.sif.build.txt"
check "it wrote the package list next to the recipe" bash -c "grep -q 'pkg==1.0' containers/one.frozen.txt"
check "it wrote a build log" bash -c "ls logs/build_one_*.log > /dev/null"
check "an existing image is not replaced without --force" bash -c "! '$B' one > /dev/null 2>&1"
cp containers/one.sif old.sif
FAKE_BUILD_EXIT=3 "$B" --force one > /dev/null 2>&1; code=$?
check "a failed build fails, leaves no .partial and keeps the old image" bash -c \
  "[[ $code != 0 && ! -e containers/one.sif.partial ]] && cmp -s old.sif containers/one.sif"
"$B" --force one > out2.txt 2>&1
check "without the package list in the image it says so" grep -q 'not in the image' out2.txt
cat > containers/run.conf <<'EOF'
IMAGE_SUFFIX_NVIDIA=-cuda
pre_build() {
  case $NAME in
    gen-cu*) DEF=containers/gen-cuda.def SIF=containers/$NAME.sif; BUILD_ARGS+=(--build-arg "CUDA_TAG=${NAME#gen-}") ;;
  esac
}
EOF
git add containers/run.conf && git -c user.email=t@t -c user.name=t commit -qm conf
RUN_VENDOR=nvidia "$B" one > /dev/null 2>&1
check "on NVIDIA the suffix applies: one-cuda.def -> one-cuda.sif" test -f containers/one-cuda.sif
RUN_VENDOR=nvidia "$B" gen-cu126 > /dev/null 2>&1
check "pre_build maps a name to its recipe and adds build arguments" bash -c \
  "grep -qE 'build --fakeroot --force --bind [^ ]*:/tmp --build-arg CUDA_TAG=cu126 $work/proj/containers/gen-cu126.sif.partial $work/proj/containers/gen-cuda.def' '$FAKE_CALLS' && [[ -f containers/gen-cu126.sif ]]"
out=$(RUN_VENDOR=nvidia "$B" --print gen-cu128)
check "--print shows recipe, image and command, and builds nothing" bash -c \
  "[[ '$out' == *'gen-cu128: containers/gen-cuda.def -> containers/gen-cu128.sif'* && '$out' == *'--build-arg CUDA_TAG=cu128'* && ! -e containers/gen-cu128.sif ]]"
cp "$work/bin/apptainer" "$work/bin/singularity"
echo 'RUNTIME_NVIDIA=singularity' >> containers/run.conf; git -c user.email=t@t -c user.name=t commit -qam pin
out=$(RUN_VENDOR=nvidia "$B" --print one)
check "RUNTIME_NVIDIA pins the build runtime on NVIDIA" bash -c "[[ '$out' == *'singularity build --fakeroot'* ]]"
out=$(RUN_VENDOR=amd "$B" --print one)
check "and AMD keeps apptainer" bash -c "[[ '$out' == *'apptainer build --fakeroot'* ]]"
out=$(RUN_VENDOR=amd "$B" --print --image one)
check "build.sh --image NAME works like the positional NAME" bash -c "[[ '$out' == *'one: containers/one.def -> containers/one.sif'* ]]"
out=$(RUN_VENDOR=amd "$B" --print one)
check "by default the recipe gets a private /tmp" bash -c "[[ '$out' == *'build --fakeroot --force --bind PRIVATE_TMP:/tmp'* ]]"
echo 'BUILD_PRIVATE_TMP=0' >> containers/run.conf; git -c user.email=t@t -c user.name=t commit -qam hosttmp
out=$(RUN_VENDOR=amd "$B" --print one)
check "BUILD_PRIVATE_TMP=0 lets it see the node's /tmp (no bind)" bash -c "[[ '$out' != *'--bind'* ]]"
echo 'BUILD_EMPTY_TMP=1' >> containers/run.conf; git -c user.email=t@t -c user.name=t commit -qam oldname
out=$(RUN_VENDOR=amd "$B" --print one)
check "the older name BUILD_EMPTY_TMP still works" bash -c "[[ '$out' == *'--bind PRIVATE_TMP:/tmp'* ]]"
check "a missing recipe is refused" bash -c "! '$B' nope > /dev/null 2>&1"
if (( fails )); then echo "$fails check(s) failed"; exit 1; fi
echo "all checks passed"
