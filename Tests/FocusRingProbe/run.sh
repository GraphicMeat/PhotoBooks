#!/bin/bash
# Temporary. Turns Keyboard navigation on, so it refuses to run outside a virtual machine.
set -euo pipefail
[ "$(sysctl -n kern.hv_vmm_present)" = 1 ] || { echo "not a virtual machine, nothing changed"; exit 3; }
out="$1"; mkdir -p "$out"
cd "$(dirname "$0")"
swift build
defaults write -g AppleKeyboardUIMode -int 2
bin="$(swift build --show-bin-path)/FocusRingProbe"
for kind in before after; do "$bin" "$kind" "$out"; done
