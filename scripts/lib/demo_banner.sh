#!/usr/bin/env bash
# The live demo's connect banner. Sourced by scripts/demo.sh, which prints it
# once the services are up, and by scripts/test-demo-banner.sh, which asserts
# on the printed text.
#
# Expects GODOT, ORACLE_URL, ORACLE_TOKEN, MODEL_BASE_URL, WORLD and
# VIEWER_PORT to be set by the caller.

isekai_demo_print_banner() {
  cat <<EOF

  異世界 — first loop services, live
  ---------------------------------------------------------------
  Oracle   ${ORACLE_URL}   (live, ${MODEL_BASE_URL})
  Viewer   http://localhost:${VIEWER_PORT}/worlds/${WORLD}/actors/player:1

  Start host (turn-based, no debug max loadout):
    ${GODOT} --path game -- \
      --oracle=${ORACLE_URL} --oracle-token=${ORACLE_TOKEN} \
      --world=${WORLD} --turn-based

  This host is a listen server: it also spawns its own player. A headless
  dedicated host is launched with --server (after the --) and has no player.

  Join from this machine:
    ${GODOT} --path game -- --connect=127.0.0.1:7777

  Join from another machine:
    ${GODOT} --path game -- --connect=<host-ip>:7777

  Join with an exported client (build it with scripts/build-desktop.sh).
  Keep the -- before --connect: the game reads its flags only after it, and
  without it the flag is silently ignored.
    Linux:               ./isekai-linux.x86_64 -- --connect=<host-ip>:7777
    Windows cmd:         isekai-windows.exe -- --connect=<host-ip>:7777
    Windows PowerShell:  & "C:\path\to\isekai-windows.exe" -- --connect=<host-ip>:7777

  Controls: WASD move, Shift sprint, Space jump, Ctrl dodge, C crouch,
            Alt sneak, hold Q (or middle mouse) for the social radial and aim
            with WASD, E observe, left mouse strike, right mouse block
            (a tight release is a parry), T talk to a nearby named NPC, Tab warp
            menu. Add --touch after the game's -- separator to preview the
            mobile controls on a desktop.

  What to expect: walk up to either named NPC and press T to type a line. The
  Oracle asks the model for that character's next line and retains the short
  transcript. You can still roll through a square's swings and answer each one
  with a strike, a dozen times or so: the oracle notices "dodge, then strike"
  as a pattern, asks the model for a skill that comes out of it, checks the
  answer against the Effect grammar and the balance band, and grants it. It
  appears in the viewer above with the name and flavour line the model wrote,
  and the node's panel shows the events that earned it.

  Ctrl-C here stops the oracle and the viewer.

EOF
}
