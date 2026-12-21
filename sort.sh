#!/usr/bin/env bash
# sus.downsort — move finished downloads into category folders.
#
# Usage: sort.sh SOURCE LOGFILE DIR_TARGET [EXTS TARGET]...
#
# Each EXTS TARGET pair is one category: a comma-separated list of extensions
# without the leading dot (they may contain dots, as in tar.gz) and the folder
# its files go to. Categories are tried in the order given and the first one
# whose extension ends the file name wins, so custom categories passed first
# take precedence over the built-in ones. DIR_TARGET receives folders (archives
# that were extracted); an empty DIR_TARGET leaves folders alone.
#
# Only the top level of SOURCE is scanned. Files still being written and
# folders still being extracted are left for a later run. Nothing is ever
# overwritten: a taken name becomes "name (1).ext". Prints "moved N",
# "failed N" and "pending N" (items to retry); exits 1 if any move failed.

set -u
shopt -s nullglob dotglob

if [ "$#" -lt 3 ] || [ $(( ($# - 3) % 2 )) -ne 0 ]; then
  echo "usage: sort.sh SOURCE LOGFILE DIR_TARGET [EXTS TARGET]..." >&2
  exit 2
fi

src=${1%/}
log=$2
dir_target=$3
shift 3

FILE_QUIET=5   # seconds a file must be untouched
DIR_QUIET=10   # seconds nothing inside a folder may have changed

[ -d "$src" ] || { echo "source not found: $src" >&2; exit 1; }
real_src=$(realpath -- "$src")
mkdir -p "$(dirname "$log")" 2>/dev/null

# One bar per monitor means one watcher per monitor: let only one sort run.
exec 9>"$(dirname "$log")/sort.lock"
if ! flock -n 9; then
  echo "moved 0"; echo "failed 0"; echo "pending 0"
  exit 0
fi

# A target that is the watched folder itself would rename files in place
# forever; such a category (or folder target) is dropped.
same_as_src() { [ "$(realpath -m -- "$1")" = "$real_src" ]; }

rule_exts=()
rule_dst=()
all_targets=()
while [ "$#" -ge 2 ]; do
  exts=${1,,}; dst=$2; shift 2
  [ -n "$exts" ] && [ -n "$dst" ] || continue
  same_as_src "$dst" && continue
  rule_exts+=("$exts")
  rule_dst+=("$dst")
  all_targets+=("$(realpath -m -- "$dst")")
done
if [ -n "$dir_target" ]; then
  if same_as_src "$dir_target"; then
    dir_target=""
  else
    all_targets+=("$(realpath -m -- "$dir_target")")
  fi
fi

now=$(date +%s)
moved=0
failed=0
pending=0

# Prints the target folder of the first category matching the name.
target_for() {
  local lname=${1,,} i e
  local -a list
  for ((i = 0; i < ${#rule_dst[@]}; i++)); do
    IFS=, read -ra list <<< "${rule_exts[i]}"
    for e in "${list[@]}"; do
      [ -n "$e" ] || continue
      if [[ "$lname" == *."$e" ]]; then
        printf '%s' "${rule_dst[i]}"
        return 0
      fi
    done
  done
  return 1
}

is_partial() {
  local name=${1,,}
  case "$name" in
    *.part|*.crdownload|*.download|*.tmp|*.!qb|*.opdownload|*.partial|*.aria2|*.filepart) return 0 ;;
  esac
  # A finished name with a partial sibling is still being written.
  local s
  for s in .part .crdownload .aria2; do
    [ -e "$1$s" ] && return 0
  done
  return 1
}

# A folder is quiet when neither it nor anything inside changed recently and no
# partial file sits inside it.
dir_is_quiet() {
  local newest
  newest=$(find "$1" -printf '%T@\n' 2>/dev/null | sort -n | tail -1)
  newest=${newest%.*}
  [ -n "$newest" ] || return 1
  [ $((now - newest)) -ge $DIR_QUIET ] || return 1
  if find "$1" -type f \( -iname '*.part' -o -iname '*.crdownload' -o -iname '*.tmp' -o -iname '*.aria2' \) -print -quit | grep -q .; then
    return 1
  fi
  return 0
}

# A folder in the source that is, or holds, one of the targets must stay put.
holds_target() {
  local real t
  real=$(realpath -- "$1")
  for t in "${all_targets[@]}"; do
    [ "$t" = "$real" ] && return 0
    [[ "$t" == "$real"/* ]] && return 0
  done
  return 1
}

unique_target() {
  local dir=$1 name=$2 base ext n=1 cand
  cand="$dir/$name"
  [ -e "$cand" ] || [ -L "$cand" ] || { printf '%s' "$cand"; return; }
  if [ -d "$src/$name" ] || [[ "$name" != *.* ]] || [[ "$name" == .* && "${name:1}" != *.* ]]; then
    base=$name; ext=""
  else
    case "${name,,}" in
      *.tar.gz|*.tar.bz2|*.tar.xz|*.tar.zst) base=${name%.*.*}; ext=".${name#"$base".}" ;;
      *) base=${name%.*}; ext=".${name##*.}" ;;
    esac
  fi
  while :; do
    cand="$dir/$base ($n)$ext"
    [ -e "$cand" ] || [ -L "$cand" ] || { printf '%s' "$cand"; return; }
    n=$((n + 1))
  done
}

move_to() {
  local path=$1 dir=$2 name target
  name=$(basename -- "$path")
  if ! mkdir -p -- "$dir"; then failed=$((failed + 1)); return; fi
  target=$(unique_target "$dir" "$name")
  if mv -n -- "$path" "$target" && [ ! -e "$path" ]; then
    moved=$((moved + 1))
    printf '%s\t%s\t%s\n' "$(date '+%F %T')" "$path" "$target" >> "$log"
  else
    failed=$((failed + 1))
    printf '%s\tFAILED\t%s\t%s\n' "$(date '+%F %T')" "$path" "$target" >> "$log"
  fi
}

for path in "$src"/*; do
  name=$(basename -- "$path")
  [[ "$name" == .* ]] && continue
  [ -L "$path" ] && continue

  if [ -d "$path" ]; then
    [ -n "$dir_target" ] || continue
    holds_target "$path" && continue
    dir_is_quiet "$path" || { pending=$((pending + 1)); continue; }
    move_to "$path" "$dir_target"
    continue
  fi

  [ -f "$path" ] || continue
  is_partial "$path" && continue
  dst=$(target_for "$name") || continue
  mtime=$(stat -c %Y -- "$path" 2>/dev/null) || continue
  [ $((now - mtime)) -ge $FILE_QUIET ] || { pending=$((pending + 1)); continue; }
  move_to "$path" "$dst"
done

echo "moved $moved"
echo "failed $failed"
echo "pending $pending"
[ "$failed" -eq 0 ]
