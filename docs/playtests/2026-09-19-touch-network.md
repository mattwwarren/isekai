# Current touch and multiplayer smoke report — 2026-09-19

This is the current smoke checklist for the mobile surface and the first
multiplayer floor. The decisions it is evidence for are D-INPUT and D-JOIN in
[ARCHITECTURE.md](../../ARCHITECTURE.md); this report is not the contract. The older [round 3 capture](2026-09-09-round-3.md) is a
historical recording: it shows the virtual stick that preceded the current
D-pad. Use the [runbook](README.md) for setup, package export, and the full
finding-to-evidence matrix.

## Findings and status

### Touch surface — automated pass

The lower-left surface is now a four-way D-pad in exploration and combat:

- Holding a direction during exploration holds the existing InputMap action.
- Tapping a direction during combat submits one discrete board step.
- The lower-right buttons remain the action and social controls.
- A free world touch still supplies strike aim.
- Desktop preview uses `--touch`.

The implementation retains the old drag helpers internally for compatibility
with movement-strength, sprint, aim, and regression paths, but it no longer
draws the analog stick as the player-facing movement surface. A screenshot of
the old knob is therefore not evidence that the current build is wrong.

### Late-join roster — automated pass

Start the listen server with floor 0 already loaded, then join from a second
client. The joining client must retain both sides of the opening roster:

- the hostile in `room:1` (`enemy:room:1:0:0`), and
- the neutral entry NPC in `room:0` (`npc:room:0:1:0`).

This ordering matters because a `MultiplayerSpawner` roster can arrive before
the reliable floor-document RPC. The client must not delete those preloaded
actors when it builds the floor document. That was the failure mode behind a
first-level multiplayer run with no good or bad NPCs: the player could only
wait for death instead of making an actionable opening choice.

The expected roster is also consistent with the tracked planning and capture
history: RFC 0004 keeps the hub clear before descent, while the entry-NPC
capture puts the neutral body beside the player and the hostile in the adjacent
room. The network regression checks the same IDs rather than relying on a
screenshot's color or position.

## Regression evidence

The focused run was:

```bash
scripts/game-tests.sh -a tests/test_networking_authority.gd \
  -a tests/test_touch_controls.gd
```

Result: **39/39 cases passed**. The adjacent floor/spawn/battle run passed
**52/52 cases**. `git diff --check` was clean before the code commit.

These are headless checks. They prove the D-pad input mapping and the packet
ordering guard; they do not prove a physical phone can reach the host or that a
friend's device renders the floor correctly. That real-device LAN capture is
still pending.

## LAN handoff

For a desktop host:

```bash
godot --headless --path game -- --server --turn-based --port=7777
```

`--headless` added by #917: without it the host opens a window that stalls its
network polling once hidden.

For a desktop client:

```bash
godot --path game -- --connect=<host-address>:7777
```

For an Android client, make a temporary Android-only setting override with the
host's current address, export the APK, and restore the setting before doing
anything else with Git:

```ini
[isekai]
default_connect_host.android="<current-host-address>"
default_connect_port.android=7777
```

```bash
ANDROID_SDK_ROOT=/path/to/android-sdk JAVA_HOME=/path/to/jdk \
  scripts/export-android.sh debug builds/isekai-debug-lan.apk
git diff -- game/project.godot
```

The final command should print nothing. Allow UDP 7777 through the host
firewall. Same-LAN and WireGuard play are in scope; public-internet play needs
an explicit route or port forward because there is no relay service.

Record the APK SHA-256, host address, port, device OS, connection topology,
host log, and a short two-client capture. Do not bake a DHCP address into the
repository or treat a headless pass as a substitute for that capture.

## Historical evidence

- [Round 3](2026-09-09-round-3.md) documents the old analog-stick surface and
  remains useful only for explaining why an older screenshot differs.
- [Entry NPC capture](2026-09-14-153-entry-npc.md) establishes the intended
  floor-zero neutral and hostile placement in a solo run.
- [RFC 0004](../rfcs/0004-the-curve-and-the-war.md) records the broader first
  floor/readability intent that the multiplayer smoke must preserve.

When a Claude transcript or agent review changes a runtime decision, transcribe
the decision, regression test, and capture requirement into a tracked RFC or
playtest report. The local Claude archive is provenance, not a shared source of
truth for the next agent.
