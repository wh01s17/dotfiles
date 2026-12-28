#!/usr/bin/env bash
# The EVO 8 mixer window, from evo8-linux (pipx install "evo8-linux[gui,usb]" &&
# evoctl setup; https://github.com/wh01s17/evo8-linux).
set -euo pipefail

case "${1:-print}" in
  print)
    # Nothing printed: the bar hides the module.
    if command -v evo8-mixer >/dev/null; then echo "󰘮"; fi
    ;;
  open)
    # evo8-mixer keeps one window: launching it again raises the running one.
    # Focusing it afterwards also switches to the workspace it is on.
    setsid -f evo8-mixer >/dev/null 2>&1
    sleep 0.5
    hyprctl dispatch 'hl.dsp.focus({ window = "class:^evo8-mixer$" })' >/dev/null 2>&1 || true
    ;;
  *)
    echo "uso: ${0##*/} [print|open]" >&2
    exit 2
    ;;
esac
