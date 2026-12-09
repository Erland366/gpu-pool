#!/bin/bash
# install.sh: put a pinned copy of pool.sh into a project, or update the one it has.
#
#   ./install.sh PROJECT_DIR [--dest tools/pool.sh] [--force]
#
# Writes PROJECT_DIR/<dest> (default tools/pool.sh) and, next to it, pool.sh.version naming the gpu-pool commit it
# came from; adds .pool/ to the project's .gitignore. Commit both files in the project afterwards, so the project's
# history records which pool.sh its jobs ran with.
#
# Safe while runners are running: the new file replaces the old one by rename, so a runner already reading the old
# file keeps it (bash reads a running script as it goes; editing that file in place can break the runner). Runners
# pick up the new version only when restarted (pool.sh stop, then start them again).
# Refuses when this gpu-pool checkout has uncommitted changes (the version must name a commit), and when the
# project's copy has local edits that would be lost (--force overwrites them).
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
project="" dest=tools/pool.sh force=0
while (( $# )); do
  case $1 in
    --dest) dest=${2:?--dest needs a path}; shift 2 ;;
    --force) force=1; shift ;;
    -h|--help) sed -n '2,14p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    -*) echo "error: unknown option $1" >&2; exit 2 ;;
    *) [[ -z $project ]] || { echo "error: one PROJECT_DIR only" >&2; exit 2; }; project=$1; shift ;;
  esac
done
[[ -n $project ]] || { sed -n '2,14p' "$0" | sed 's/^# \{0,1\}//'; exit 2; }
[[ -d $project ]] || { echo "error: $project is not a directory" >&2; exit 1; }
[[ -z $(git -C "$here" status --porcelain) ]] || {
  echo "error: $here has uncommitted changes; commit them first so the installed copy names a real version" >&2; exit 1; }
sha=$(git -C "$here" rev-parse HEAD)
desc=$(git -C "$here" describe --tags --always 2>/dev/null || echo "${sha:0:7}")
target="$project/$dest"; verfile="$(dirname "$target")/pool.sh.version"

known_version() {  # FILE -> 0 if it equals pool.sh at some gpu-pool commit (so it has no local edits)
  local c
  for c in $(git -C "$here" log --format=%H -- pool.sh); do
    git -C "$here" show "$c:pool.sh" | cmp -s - "$1" && return 0
  done
  return 1
}
if [[ -f $target && $force == 0 ]] && ! cmp -s "$here/pool.sh" "$target" && ! known_version "$target"; then
  echo "error: $target matches no gpu-pool version (local edits?); --force overwrites it. Differences:" >&2
  diff "$target" "$here/pool.sh" | head -20 >&2 || true
  exit 1
fi

mkdir -p "$(dirname "$target")"
tmp="$target.tmp.$$"; cp "$here/pool.sh" "$tmp"; chmod +x "$tmp"; mv -f "$tmp" "$target"
printf 'gpu-pool %s %s https://github.com/Erland366/gpu-pool\n' "$sha" "$desc" > "$verfile.tmp.$$"
mv -f "$verfile.tmp.$$" "$verfile"
gi="$project/.gitignore"
grep -qxE '/?\.pool/?' "$gi" 2>/dev/null || { echo '.pool/' >> "$gi"; echo "added .pool/ to $gi"; }
echo "installed gpu-pool $desc at $target (version in $verfile)"
echo "next: commit $dest and $(dirname "$dest")/pool.sh.version in the project; restart runners to use it"
