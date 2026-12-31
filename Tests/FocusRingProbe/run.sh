#!/bin/bash
# Temporary. Turns Keyboard navigation on, so it refuses to run outside a virtual machine.
set -euo pipefail
[ "$(sysctl -n kern.hv_vmm_present)" = 1 ] || { echo "not a virtual machine, nothing changed"; exit 3; }
mkdir -p "$1"; out="$(cd "$1" && pwd)"
cd "$(dirname "$0")"
swift build
defaults write -g AppleKeyboardUIMode -int 2
bin="$(swift build --show-bin-path)/FocusRingProbe"
for fix in none flush repost nested async; do
  mkdir -p "$out/$fix"; echo "== $fix"
  RING_FIX=$fix "$bin" after "$out/$fix" || echo "FAILED $fix"
done
