#!/bin/bash
# install.sh: put pinned copies of gpu-pool's scripts into a project, or update the ones it has.
#
#   ./install.sh PROJECT_DIR [--dir tools] [--force]
#
# Writes PROJECT_DIR/<dir>/pool.sh (the job queue), <dir>/run.sh (the container launcher), <dir>/build.sh (the
# image builder) and <dir>/gpu-pool.version naming the gpu-pool commit they came from (it replaces an older
# pool.sh.version); adds .pool/, /containers/.build-cache/, /containers/*.sif.partial and /containers/*.sif.build.txt
# to the project's .gitignore. Commit them in the project
# afterwards, so the project's history records which version its jobs ran with.
#
# Safe while runners are running: each new file replaces the old one by rename, so a process already reading the old
# file keeps it (bash reads a running script as it goes; editing that file in place can break it). Runners pick up
# the new pool.sh only when restarted (pool.sh stop, then pool.sh start).
# Refuses when this gpu-pool checkout has uncommitted changes (the version must name a commit), and when a project
# copy has local edits that would be lost (--force overwrites them).
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
FILES=(pool.sh run.sh build.sh)
project="" dir=tools force=0
usage() { awk 'NR > 1 && /^#/ {sub(/^# ?/, ""); print; next} NR > 1 {exit}' "$0"; }
while (( $# )); do
  case $1 in
    --dir) dir=${2:?--dir needs a path}; shift 2 ;;
    --force) force=1; shift ;;
    -h|--help) usage; exit 0 ;;
    -*) echo "error: unknown option $1" >&2; exit 2 ;;
    *) [[ -z $project ]] || { echo "error: one PROJECT_DIR only" >&2; exit 2; }; project=$1; shift ;;
  esac
done
[[ -n $project ]] || { usage; exit 2; }
[[ -d $project ]] || { echo "error: $project is not a directory" >&2; exit 1; }
[[ -z $(git -C "$here" status --porcelain) ]] || {
  echo "error: $here has uncommitted changes; commit them first so the installed copies name a real version" >&2; exit 1; }
sha=$(git -C "$here" rev-parse HEAD)
desc=$(git -C "$here" describe --tags --always 2>/dev/null || echo "${sha:0:7}")
dest="$project/$dir"

known_version() {  # NAME FILE -> 0 if FILE equals NAME at some gpu-pool commit (so it has no local edits)
  local c
  for c in $(git -C "$here" log --format=%H -- "$1"); do
    git -C "$here" show "$c:$1" 2>/dev/null | cmp -s - "$2" && return 0
  done
  return 1
}
for f in "${FILES[@]}"; do
  t="$dest/$f"
  if [[ -f $t && $force == 0 ]] && ! cmp -s "$here/$f" "$t" && ! known_version "$f" "$t"; then
    echo "error: $t matches no gpu-pool version (local edits?); --force overwrites it. Differences:" >&2
    diff "$t" "$here/$f" | head -20 >&2 || true
    exit 1
  fi
done

mkdir -p "$dest"
for f in "${FILES[@]}"; do
  tmp="$dest/$f.tmp.$$"; cp "$here/$f" "$tmp"; chmod +x "$tmp"; mv -f "$tmp" "$dest/$f"
done
printf 'gpu-pool %s %s https://github.com/Erland366/gpu-pool\n' "$sha" "$desc" > "$dest/gpu-pool.version.tmp.$$"
mv -f "$dest/gpu-pool.version.tmp.$$" "$dest/gpu-pool.version"
[[ -f $dest/pool.sh.version ]] && rm -f "$dest/pool.sh.version" && echo "removed the older $dir/pool.sh.version"
gi="$project/.gitignore"
grep -qxE '/?\.pool/?' "$gi" 2>/dev/null || { echo '.pool/' >> "$gi"; echo "added .pool/ to $gi"; }
for pat in /containers/.build-cache/ '/containers/*.sif.partial' '/containers/*.sif.build.txt'; do
  # build.sh's download cache, an unfinished build, and the per-image build record (local to that image file, like
  # the .sif and its .sha256)
  grep -qxF -e "$pat" -e "${pat#/}" "$gi" 2>/dev/null || { echo "$pat" >> "$gi"; echo "added $pat to $gi"; }
done
echo "installed gpu-pool $desc: $dir/pool.sh, $dir/run.sh, $dir/build.sh (version in $dir/gpu-pool.version)"
echo "next: commit them in the project; restart runners to use the new pool.sh"
