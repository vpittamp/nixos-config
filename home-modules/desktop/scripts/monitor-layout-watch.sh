#!/usr/bin/env bash
# monitor-layout-watch - re-apply the connector-agnostic display layout whenever
# the set of connected monitors changes (hot-plug / unplug).
#
# Why: sway has no "on output change" config hook, and the lid bindswitch only
# fires on lid open/close. So a monitor plugged in mid-session (lid unchanged)
# is just auto-enabled by sway at position 0,0 — stacked on the laptop panel,
# which looks like a *mirrored* display. This watches sway's output events and,
# when the set of active monitors actually changes, re-runs the lid-clamshell
# handler for the current lid state (which tiles externals left-to-right).
#
# It keys off the *set of active output names*, not every output property, so
# the re-layout it performs (which itself emits output events) does not loop.
set -uo pipefail

LID_GLOB='/proc/acpi/button/lid/*/state'
STATE_FILE="${XDG_CONFIG_HOME:-$HOME/.config}/sway/output-states.json"

current_set() {
  swaymsg -t get_outputs 2>/dev/null \
    | jq -r '[.[] | select(.active) | .name] | sort | join(",")'
}

# True when two active outputs' RECTANGLES overlap — i.e. the displays are
# genuinely mirrored/stacked at the same coordinates. This is the signature of
# the "reverted to duplicate" state: a sway reload (or anything that re-runs the
# static output config) drops every output to position 0,0.
#
# The overlap test must be 2D. lid-clamshell's extended layout deliberately
# places the Samsung directly ABOVE the built-in panel (same x-range, disjoint
# y-ranges); a horizontal-only check reads that intended column as "mirrored"
# and re-applies the layout on every output event — an infinite re-apply loop
# (constant output reconfiguration: glitchy UI, cursor state churn, and any
# manual `swaymsg output` change instantly reverted). Edges that merely touch
# do NOT count as overlap.
mirrored() {
  swaymsg -t get_outputs 2>/dev/null | jq -e '
    [ .[] | select(.active)
      | {x: .rect.x, y: .rect.y,
         X: (.rect.x + .rect.width), Y: (.rect.y + .rect.height)} ] as $r
    | [ range(0; $r | length) as $i
        | range($i + 1; $r | length) as $j
        | ($r[$i].x < $r[$j].X and $r[$j].x < $r[$i].X
           and $r[$i].y < $r[$j].Y and $r[$j].y < $r[$i].Y) ]
    | any
  ' >/dev/null 2>&1
}

apply_layout() {
  "$HOME/.local/bin/lid-clamshell" auto
}

# Re-apply when the per-output enable/disable preferences change or when the
# laptop lid state changes. The Quickshell displays dialog writes output-states.json
# (via `i3pm display toggle-output`); lid-clamshell reads it to decide which
# externals stay live. Watching the lid state here guarantees that opening or
# closing the laptop recovers within 1s even if Sway's lid bindswitch is missed.
watch_output_states() {
  local last_state="" cur_state=""
  local last_lid="" cur_lid=""
  local lid_file=""
  local candidate
  for candidate in /proc/acpi/button/lid/*/state; do
    if [ -r "$candidate" ]; then
      lid_file="$candidate"
      break
    fi
  done

  # Zero-fork sleep using an unlinked O_RDWR FIFO + bash builtin `read -t`.
  # Avoids spawning `stat`, `cat`, and `sleep` every second (which burned >30s
  # of CPU per half hour on laptops).
  local timer_fifo="${XDG_RUNTIME_DIR:-/tmp}/monitor-layout-watch.$$.fifo"
  local use_fifo=0
  if mkfifo "$timer_fifo" 2>/dev/null; then
    exec 9<>"$timer_fifo"
    rm -f "$timer_fifo"
    use_fifo=1
  fi

  local initialized=0
  while :; do
    cur_state=""
    if [ -r "$STATE_FILE" ]; then
      IFS= read -r -d '' cur_state < "$STATE_FILE" 2>/dev/null || true
    fi
    cur_lid=""
    if [ -n "$lid_file" ] && [ -r "$lid_file" ]; then
      IFS= read -r cur_lid < "$lid_file" 2>/dev/null || true
    fi
    if [ "$initialized" = 1 ]; then
      if [ "$cur_state" != "$last_state" ]; then
        apply_layout
      elif [ -n "$cur_lid" ] && [ "$cur_lid" != "$last_lid" ]; then
        apply_layout
      fi
    else
      initialized=1
    fi
    last_state="$cur_state"
    last_lid="$cur_lid"
    if [ "$use_fifo" = 1 ]; then
      read -r -t 2 -u 9 _ 2>/dev/null || true
    else
      sleep 2
    fi
  done
}
watch_output_states &

# Settle, record the initial monitor set, and lay it out once (covers login).
sleep 1
last="$(current_set)"
apply_layout

# React to subsequent output events: a changed monitor set (hot-plug/unplug) OR
# a mirrored/overlapping layout (e.g. a sway reload reset every output to 0,0).
# Re-applying changes positions, which emits more output events — but by then the
# set is stable and the layout is no longer mirrored, so it converges (no loop).
swaymsg -t subscribe -m '["output"]' 2>/dev/null | while read -r _; do
  sleep 0.4                      # let outputs settle / debounce bursts
  cur="$(current_set)"
  if [ "$cur" != "$last" ] || mirrored; then
    last="$cur"
    apply_layout
  fi
done
