#!/bin/zsh
# Renders a fixed set of stills and reports with two builds and checks that they match byte for byte.
#
#   scripts/regression.sh [BASE]     BASE: a commit, branch or tag (default: HEAD)
#
# The base is built in a temporary git worktree, the working tree as it is. Each build renders the same 27 cases (presets, the
# radio view and its measurements, falls, apples, the gas checks, file export and import); pictures must be identical, and so must
# every printed line except timings. Rendering is deterministic, so any difference is a real change: in the picture, the physics or
# the numbers. A refactor must pass this; a change meant to alter the picture should alter only what it means to.
#
# Takes a few minutes. Settings are kept in a temporary folder (BH_HOME) and the 3-D gas's saved state is not used (BH_NOSTATE).
# The outputs stay in the folder printed at the end, for a closer look.
set -e
cd "$(dirname "$0")/.."
BASE=${1:-HEAD}
WORK=$(mktemp -d -t blackhole-regression)
REPO=$(git rev-parse --show-toplevel)
PKG=${PWD#$REPO/}   # this package's folder within the repository

echo "Building $BASE…"
git worktree add --detach "$WORK/base" "$BASE" >/dev/null
keep=   # (set when something differs: the outputs stay, to be looked at)
trap 'git worktree remove --force "$WORK/base" >/dev/null 2>&1 || true; [ -n "$keep" ] || rm -rf "$WORK"' EXIT
(cd "$WORK/base/$PKG" && swift build -c release --product BlackHole >/dev/null)
echo "Building the working tree…"
swift build -c release --product BlackHole >/dev/null

render() {   # render BINARY OUTDIR
  local BIN=$1 OUT=$2 i=0
  mkdir -p "$OUT"
  local H=$(mktemp -d); export BH_HOME=$H BH_NOSTATE=1
  run() { i=$((i + 1)); local n=$(printf %02d $i); "$BIN" "${@//@/$OUT/$n}" > "$OUT/$n.txt" 2>&1; echo "exit $?" >> "$OUT/$n.txt"; }
  local S=(--size 640x400)
  run --render @.png $S
  run --render @.png $S --gargantua
  run --render @.png $S --preset "M87*" --flux --polstats
  run --render @.png $S --preset "Sgr A*"
  run --render @.png $S --3c273
  run --render @.png $S --quasar
  run --render @.png $S --look '{"fieldLines":true,"spin":-0.9,"charge":0.3}'
  run --render @.png $S --apple 20,45 --applefrom 30,0.3,2
  run --render @.png $S --apple 100 --applefrom 20,0.5,1.57 --look '{"mass":10,"light":1e-9}'
  run --render @.png $S --fall 3
  run --render @.png $S --slingshot 4
  run --render @.png $S --dist 60 --tilt 0.05 --yaw 0.2 --pitch -0.1 --speed 0.6 --time 3
  run --render @.png $S --flowstats --rates --inflow --profile --evolve 60
  run --render @.png $S --windtest --flowstats --evolve 30
  run --render @.png $S --look '{"deep":true}' --deep 1
  run --render @.png $S --preset "Cyg X-1" --gas 2 --stale 0.5
  run --render @.png $S --look '{"supply":2,"mass":1e9,"spin":0.95,"flux":40,"edge":200}'
  run --presets
  run --qsed
  run --qsed --lamp 5,3 --look '{"supply":1,"mass":1e9}'
  run --export "$OUT/gargantua.blackhole" --gargantua
  run --render @.png $S --open "$OUT/gargantua.blackhole"
  run --render @.png $S --preset "M87*" --sed --sedpackets 20000
  run --render @.png $S --quiet --vortices 20 --track 10 --evolve 40
  run --render @.png --size 300x200 --ss 1 --apple 10 --alltiles
  run --render @.png $S --preset "Sgr A*" --beam 20 --beamcheck --look '{"pol":true}'
  run --render @.png $S --preset "M87*" --radiogas Sources/BlackHole/Resources/GasGR/states/0.5.bhgas --fitflux 0.5 --polstats
  rm -rf "$H"
}
echo "Rendering with $BASE…"; render "$WORK/base/$PKG/.build/release/BlackHole" "$WORK/before"
echo "Rendering with the working tree…"; render "$PWD/.build/release/BlackHole" "$WORK/after"

timing=' ms\| s)\|in [0-9.]* s\|M of flow in'   # lines that report how long something took
bad=0
for f in "$WORK"/before/*.png "$WORK"/before/*.blackhole; do
  cmp -s "$f" "$WORK/after/${f:t}" || { echo "differs: ${f:t}"; bad=1; }
done
for f in "$WORK"/before/*.txt; do
  if ! diff <(grep -v "$timing" "$f") <(grep -v "$timing" "$WORK/after/${f:t}") > "$WORK/${f:t:r}.diff"; then
    echo "differs: ${f:t} (see ${f:t:r}.diff)"; bad=1
  fi
done
if [ $bad = 0 ]; then echo "Identical: every picture, file and printed line (but timings)."; else keep=1; echo "Outputs: $WORK"; exit 1; fi
