#!/usr/bin/env bash
# Isolate the Practice project from the all-resources production presets.
set -euo pipefail

die() { printf 'commitment: %s\n' "$*" >&2; exit 1; }
mode="${1:-}"
case "$mode" in
  preview|verify|windows|controls) ;;
  replay)
    [[ $# == 2 && -d "$2" ]] || die "replay requires an existing attempt directory"
    attempt="$(cd "$2" && pwd -P)"
    ;;
  *) die "usage: $0 preview|verify|windows|controls|replay <attempt-directory>" ;;
esac
cd "$(dirname "$0")/.."
root="$(pwd -P)"
revision="$(git rev-parse HEAD)"
short="$(git rev-parse --short HEAD)"
godot_bin="${GODOT:-godot}"
version="$("$godot_bin" --version | tr -d '\r')"
[[ "$version" == 4.7.2.stable.official.* ]] || die "expected Godot 4.7.2 stable official, got $version"

require_clean() {
  [[ "$(git rev-parse HEAD)" == "$revision" ]] || die "HEAD changed during build"
  local status
  status="$(git status --porcelain --untracked-files=all)"
  [[ -z "$status" ]] || die "Windows packaging requires a clean commit"
}
if [[ "$mode" == windows ]]; then require_clean; fi
if [[ "$mode" == verify ]]; then
  # Both source trees come from the same commit. A dirty local mirror
  # would otherwise report success for code the developer never tested.
  changes="$(git status --porcelain --untracked-files=all -- game playtests/commitment)"
  [[ -z "$changes" ]] || die "verify tests HEAD ($short). Commit game and room edits first."
fi

out="$root/builds/commitment"
mkdir -p "$out"
work="$(mktemp -d "$out/stage.XXXXXXXX")"
stage="$work/game"
# Imports should not write editor preferences into a shared desktop profile.
editor=(env XDG_CONFIG_HOME="$work/config" XDG_CACHE_HOME="$work/cache" "$godot_bin")
cleanup() {
  if [[ -d "$work" && "$(cd "$work" && pwd -P)" == "$out"/stage.???????? ]]; then
    rm -rf -- "$work"
  fi
}
trap cleanup EXIT
git archive "$revision" game | tar -xf - -C "$work"
mkdir "$stage/commitment"
if [[ "$mode" == preview ]]; then
  git ls-files -co --exclude-standard -z -- playtests/commitment |
    tar --null -T - -cf - | tar -xf - --strip-components=2 -C "$stage/commitment"
else
  git archive "$revision:playtests/commitment" | tar -xf - -C "$stage/commitment"
fi
test -s "$stage/.godot/global_script_class_cache.cfg"
test -s "$stage/contract/schema/common.json"
test -s "$stage/commitment/room.tscn"
sed -i \
  -e 's/^config\/name="isekai"$/config\/name="The Descent - Practice - Build 5 D2"\nconfig\/use_custom_user_dir=true\nconfig\/custom_user_dir_name="DescentPracticeB1"/' \
  -e "/^config\\/name=/a config/version=\"5.2.0-$short\"" \
  -e 's|^run/main_scene="res://main.tscn"$|run/main_scene="res://commitment/room.tscn"|' \
  -e '/^\[display\]$/a window/size/viewport_width=1280\nwindow/size/viewport_height=720' \
  "$stage/project.godot"
grep -qx 'run/main_scene="res://commitment/room.tscn"' "$stage/project.godot"
grep -qx 'config/custom_user_dir_name="DescentPracticeB1"' "$stage/project.godot"
# Do not include the campaign entry or the development probes in the pack.
sed -i 's|^exclude_filter=""$|exclude_filter="main.tscn,tools/play/*,commitment/tests/*,reports/*"|' \
  "$stage/export_presets.cfg"
# First import builds the font cache used by the global theme. Check a warm
# import too: the editor can return success even after script parse errors.
run_checked() {
  local log="$1"
  shift
  if ! "$@" >"$work/$log" 2>&1 || grep -E '^(SCRIPT )?ERROR:' "$work/$log"; then
    tail -n 30 "$work/$log" >&2
    die "$log failed"
  fi
}
env XDG_DATA_HOME="$work/import-data" "${editor[@]}" --headless --path "$stage" --import >"$work/bootstrap.log" 2>&1 ||
  { tail -n 30 "$work/bootstrap.log"; die "initial import failed"; }
run_checked import.log env XDG_DATA_HOME="$work/import-data" "${editor[@]}" --headless --path "$stage" --import

if [[ "$mode" == preview ]]; then
  env XDG_DATA_HOME="$work/preview-data" "$godot_bin" --path "$stage"
  exit
fi

driver=res://commitment/tests/replay_driver.gd
drive() {
  local job="$1" action="$2" path="$3"
  shift 3
  run_checked "$job.log" env XDG_DATA_HOME="$work/data-$job" timeout 240 "$godot_bin" \
    --headless --path "$stage" "$@" -s "$driver" -- "$action" "$path"
  grep -E '^Checked [1-9][0-9]* ' "$work/$job.log" || die "$job made no comparisons"
}
if [[ "$mode" == replay ]]; then
  drive local replay "$attempt"
  exit
fi
if [[ "$mode" == controls ]]; then
  results="$(mktemp -d "$out/controls-$short.XXXXXXXX")"
  printf 'Synthetic controls: %s\n' "$results"
  drive controls controls "$results"
  drive pilot replay "$results/attempt-1"
  exit
fi

fixture_value() {
  local value
  value="$(sed -n "s/^const $1 := //p" "$stage/commitment/practice.gd")"
  [[ -n "$value" ]] || die "missing fixture setting $1"
  printf '%s' "${value//\"/}"
}
write_guide() {
  local fixture wave seed active approach late broken intercept_seed route_seed
  fixture="$(fixture_value REVISION)"
  wave="$(fixture_value WAVE_REVISION)"
  seed="$(fixture_value SEED)"
  active="$(fixture_value ACTIVE_WAVE)"
  approach="$(fixture_value APPROACH)"
  late="$(fixture_value LATE)"
  broken="$(fixture_value BROKEN)"
  intercept_seed="$(fixture_value INTERCEPT_SEED)"
  route_seed="$(fixture_value ROUTE_SEED)"
  cat >"$1" <<EOF
The Descent | Build 5 D2 | Commitment Window
Private, unsigned Windows x64 playtest. Extract the ZIP and run Commitment.exe.
Launch offline with no arguments. No installation or account needed.
The optional comparison keeps your actions, timing and optional answers on
this computer. Choose a room and Begin, or select Ordinary Practice to
decline. Declining saves only that choice. Leave set returns to Practice.

Tap or click a fighter to add a strike. Use the movement buttons to step.
Tab moves focus. Space selects. Shift + arrow, letter or W adds an action.
Undo or Clear edits the plan. Enter or Commit plays it. Quick acts now.
Release a held direction or use Esc to stop travel after the current window.
Pause suspends charting. Reuse restores an accepted chart.
Review cycles observed swings in Active.
End attempt or R offers a rewardless retry, a different route, or the next
fighter. You may skip questions, leave without revealing or close at any time.

======================================================================
Evaluator only — read after play
======================================================================

Run Starter first, then the four anonymous fighters in the recorded order.
Keep the room fixed. Practice suppresses attacks and reactions. Active
keeps them. Do not coach or infer interest from outcomes or time.
After all five attempts ask, in order:
Which route, if any, became possible?
If you missed, what do you think caused the miss?
What, if anything, would you change on another attempt?
If you stood still, did that feel like your choice?
If you tried an extra strike, was it worth the risk to you?

Submit, skip, mark uncertainty or decline feedback. Only Reveal shows
placements. Leave the project decision pending until the player explicitly
chooses Continue, Revise or Stop. Stopping a set is separate from a verdict.
An interruption is never a refusal. No threshold or automatic next step.

Local evidence
Windows: %APPDATA%\\DescentPracticeB1\\evaluation
Godot: user://evaluation/<session>/<attempt>/ (attempt-0, attempt-1, ...).
Keep files private and under the player's control. Never package or upload.
Session index.json lists attempts and completion. observations.json holds
order, status, voluntary retry links, route changes, answers and decisions.
A missing response is unanswered. Skip, Unsure and Decline are explicit.
An unfinished checkpoint may be all that remains after a forced close.
Each attempt has start.json, manifest.json and immutable window-N.json
chunks. Format 1 uses tagged JSON pairs, typed vectors, decimal integers
and exact float bytes. Each chunk includes the accepted chart or automatic
advance, frozen orders, pending phases, settled facts, per-witness SHA-256
and authority SHA-256. No subjective response or wall time enters replay.
From the matching source checkout run
  scripts/build-commitment.sh replay <attempt-directory>
Read the checked count. On failure inspect the first incompatible setting,
rejected input, missing chunk or first differing window, tick, batch,
ordinal and authority or witness digest. Preserve the originals. Use
  scripts/build-commitment.sh controls
to repeat fixed openings, pilots, exchanges and prior controls locally. The new synthetic
controls.json includes rejections with reasons. Earlier traces with missing
or incompatible settings remain unsupported. New controls are new evidence.

Manifest totals are per actor. Chunks also report per-window measures.
Launches count once at start. Cycles count recovered strikes. Impacts list
ticks. Contacts list resolved bodies, hits require damage. Empty misses,
prevention, deflections, pulled blows, shortfalls, skips and defeats are
separate. Compare comfortable and pushed actions, defenses, integrated
returns and separately paid follows. Spent and refill are actual Body
points, separate from HP. Distance is traveled pixels. Exposure counts
elapsed ticks in reach of any living enemy once, at held positions.
Preview exposure is an estimate. Locked and outstanding ticks, debt,
next readiness, last kill and first free use the fight clock.
Observation intervals are monotonic milliseconds. Thinking is a proxy
from chart opening until first edit. Editing, repeat, watching, waiting,
choice, review, Pause and loss of focus are separate. Missing means unobserved.
Zero means measured zero. Exclude synthetic runs from human comparisons.
Headless and editor previews use isolated synthetic data only.

Check Long wave at 844x390 and 1280x720. Choose More, 21 free, Quick,
Back once and release. In the next window Est. D and Est. F should clear
the fighters and point to hollow dashed-line endpoints. Pick each body
and badge. Inspect each size independently.
Verify SHA-256 and ZIP integrity, extract into a fresh directory and
launch that copy on Windows. Check the offline prompt, commit, retry,
concealment, recording and decline in a separate verification profile.
Archive checks alone cannot confirm launch or readable controls.

Compare fighters
Choose More, then Solo grunt. Press A for one clean strike against a
stationary 10 HP grunt. Choose another fighter and press A again. Compare
impact time and Body, then try the same plan in Long wave or Active wave.

Starter begins with 50 Dexterity, Strength and Constitution and no points.
The four floor-five fighters share that base and 21 points to place.
* F5 +20 Dex +1 Str is the fast fighter called Floor five below.
* More > +20 Str +1 Dex reverses those placements.
* More > 7 each adds 7 Dexterity, 7 Strength and 7 Constitution.
* More > 21 free leaves all 21 points unspent.
Choosing a fighter or room starts a fresh attempt. R or Retry repeats
the setup. Broken route loads the fast fighter and preset on Retry until
you explicitly select a fighter.

More also opens Flank and Split. Flank places attackers at uneven distances.
Split brings them in from separate directions. Both have live attacks
and reactions. Watch for a new arrival beyond the opening field of view.

Quick actions and travel
With an empty plan, open Quick and tap or click a direction, a Hit button
or Wait. Keyboard shortcuts are arrows to step, a visible target's letter
(A-I) to strike and W to wait. Each commits a full window. Stationary four
accepts strikes only.
Hold an arrow key, or hold a Quick direction with the mouse or one finger,
to repeat after each quiet window. Release, press Esc or choose Stop
even during playback to prevent another step. A sight change, nearby
action, blocked landing or loss of focus also stops travel. Check the
Stopped message and press again to resume. The current window plays out.

Plans and pilots
Tab and Shift+Tab move focus. Space activates a button. Enter commits.
Choose Edit to leave Quick. Tap a fighter to add a strike or hold Shift
with a letter, arrow or W to add an action. In active rooms Person tracks
a fighter. For Place, tap the field or move with arrows and press P.
Planning takes no fight time. Scroll to edit long plans.

With an empty plan, open Quick and choose Draft · nearest or Draft · intercept.
Nearest orders visible enemies by distance. Intercept uses observed motion
to estimate where they might go. They strike in reach, approach or wait.
Review the draft, edit it or commit it unchanged. Try both on the same
fighter, then change fighter and use Reuse to compare identical orders.
Est. marks forecasts based on what you could see. Dashed projections use
recent movement. A fighter can change course and a strike can miss.
Observed records what happened during playback.

Reuse copies the last accepted plan for this format, even after Retry.
Stationary four keeps its own strike list. Other rooms share action plans.
Place aim stays fixed. Remove and re-enter any missing target before
committing. Move a row earlier with its up arrow or remove it with ×.

Effort | How much is one more strike worth?
Easy means comfortable. In Long wave or Active, open Effort. Push all
changes the whole plan and future choices. Ease all restores Easy.
Move and Strike change one type. Tap Easy or Push on a row to override it.
Choose Profiles to return to the fighter controls.
A red band marks extra recovery. Review the estimate before committing.
The observed log scrolls. Compare motion, stumble and extra recovery.
Retry starts a new attempt with the same seed and comfortable defaults.

Start each comparison on Floor five in Long wave. Retry between orders.
Tap targets or hold Shift while typing the letters to build each sequence.
* D E F C costs 60 Body. Impacts land at 140, 490, 840 and 1190.
  First free at 1400. Choose Effort and Push all on the same order.
  Impacts move to 112, 392, 672 and 952. Spend 80 Body, save 280 motion
  ticks and pay 224 extra recovery ticks. First free at 1344.
* Push D E F C G. G starts at 1120 and hits at 1232. Spend 100 Body.
  Motion ends at 1400. The next window starts with 280 ticks locked.
  Add Wait there to see it start at 1680. Try the same five on Easy.
* Push D E F C Back. Expect the stride to overshoot to y=64 at 1330.
* Push D E G C F. F deflects at 1232. One 350-tick stumble delays
  the 280 ticks of extra recovery. Wait in the next window starts at 2030.
* For a full clear, commit each group separately, first Easy, then retry
  and Push all. Keep the same setting through the five windows.
  D E F C / G B / H / Wait / A I
  Easy last kill 6090, first free 6300. Pushed last kill 5992 with
  112 ticks owed, first free 6272. Compare remaining Body before Retry.
* Repeat D E F C in Active wave, first Easy then pushed. Try adding G.
  Incoming strikes and responses stay live. Watch E deflect at 392 on
  the pushed route. In Approach try A B C D on both settings. Pushing
  clears at 952 with 224 owed. First free at 1344.

Was the extra strike tempting? Could you explain its price, including the
following window? Did the result invite another attempt?

Earlier comparisons | Use Easy throughout
Long wave (A-I) starts with nine moving grunts. On Floor five try D, E, F,
then Back. Commit and watch the survivors approach. Try Wait or C instead
of Back. Stationary four (A-D) keeps the original fixed targets and strikes.
Tap or left-click a figure or letter to strike. In Long wave, add a step
with a direction button or spend time with Wait. Dots show planned travel.
Exposure estimates time in reach at current enemy positions. A step can
be blocked. Locked actions carry into the next window.
Move an action earlier with the up arrow on its row.
Use the cross to remove one, Backspace to undo or Clear to start over.
Enter or Commit plays the chart. Right-click with an empty chart for one strike.
Grunts cannot attack or react in Solo grunt, Stationary four or Long wave.
No rewards, progression or campaign saves.
Active wave and Approach enable incoming strikes and paid reactions.
Choose Floor five, Approach and Person. Chart A, B, D, C. Compare On time
and One tick late. Tap Review to cycle through swings. Compare release at 839,
D's position at 840 and contact. Try Place on the field instead, or change
the order to A, B, C, D. A dashed line is an estimate. A solid arc shows
release. Reuse the chart and remove missing targets.

In Approach choose Broken route. Compare the preset with Always on strike B
against the same route after tapping Always to select If reached. Continue
keeps a section going. Always starts another section. Try editing the route.
Retry restores the setup. Watch the Body charges and time until you're free.

From Active wave or Approach open Defense. Choose Charge and Reserve a
parry, then Commit. Compare Waiting with Reuse. Change First to a side,
or switch Novice to Mastery and reuse the chart. Change Parry to Dodge
and select a direction. Try Repeat with Spaced on Floor five. In Duel
reserve 1260 ticks then strike A. Actions restores profile controls.
Preparation takes 70 ticks. Allow 140 for motion and 140 for recovery.
A novice pays for a separate strike. Mastery returns in 70 ticks.
Watch for openings, unused time and recovery owed in the next window.
After playing Charge and Waiting with the same chart, consider both questions.
Did standing still feel like a decision?
What did you change when the opponent waited?

From Active wave or Approach, use Actions if Defense is open.
Choose Gap, Starter, Pass, Commit. Compare the contested stop at x=16
with Floor five, Reuse, Commit to clear at x=64. Then try Sealed and
Reuse. Dots show the plan. The log gives the actual stop and ready tick.
Pass is a two-step move from the entrance. Ordinary Right is one step.

Choose Crossing and Starter. Turn Pull if ally on before choosing A.
Commit. Compare Late with Reuse and Review the contact with ally B.
Retry resets the toggle. Reuse copies the order on each strike.
Try again with Pull off, or use Place on the far side of B's path.
An early stop still spends Body and the full recovery time.
Close the window to exit.

Commit $revision
Godot $version
Floor five $(fixture_value FLOOR_FIVE)
Solo grunt $(fixture_value SOLO)
Flank $(fixture_value FLANK) and Split $(fixture_value SPLIT) seed $intercept_seed
Long wave $wave
Stationary four $fixture
Practice seed $seed
Active wave $active and Approach ($approach, $late) seed $intercept_seed
Broken route $broken seed $route_seed
Defense $(fixture_value CHARGE), $(fixture_value WAITING), $(fixture_value SPACED), $(fixture_value DUEL) seed $intercept_seed
Gap $(fixture_value GAP), $(fixture_value SEALED) seed $intercept_seed
Crossing $(fixture_value EARLY), $(fixture_value CROSS_LATE) seed $(fixture_value CROSS_SEED)
The room has 150 cases in 20 suites (examples, sim, editor, playback,
room, wave, steps, intercept, exchange, carry, defense, passage, pull, effort,
matched, controls, witness, replay, measures, trial).
These timings apply only to the playtest fixtures.
Effort $(fixture_value EFFORT_REVISION). Steps use 75% of comfortable ticks,
+3 Body and 42 debt. Strikes use 80%, +5 Body and 56 debt. Round once
to the nearest tick after scaling the full motion, including both Pass
steps. Wind-up uses the new duration. Each push adds 350 strain.
Recovery, Wait and idle time remove one strain per tick. Higher strain
raises the chance of overshooting or deflecting. No roll during planning.
Body refills at 6 per 1000 elapsed fight ticks, up to 150.
1400 ticks per window. No equipment. Grunt speed 1. Comfortable timings follow.
Strike ticks = round(700 * 2^((50 - Dexterity) / 20)). Wind-up rounds
to 40% of duration. Turn up to 30 degrees. Release one tick before impact.
Active step ticks interpolate 420 to 280 over Dexterity 50 to 70, clamped
and rounded. Wait 280. Grunt step or strike 700. Spaced steps 140 and 1120.
In Approach D arrives at 840 or 841.
In Gap guard A can start at $(fixture_value GUARD_READY) and reach the lane at 840.
Pass takes 840 ticks for Starter or 560 for Floor five. A tie stops you.
In Crossing B enters at 278 or 280, then takes 700 ticks to leave.
Starter releases at 279, contacts at 280 and recovers at 700.
Only recognition before release can stop the blow. A waits until 980.
EOF
}

gdformat --check "$stage/commitment"
gdlint "$stage/commitment"
run_checked smoke.log env XDG_DATA_HOME="$work/smoke-data" "$godot_bin" --headless --path "$stage" --quit-after 4
if git grep -n -i -E 'res://commitment/|playtests/commitment|DescentPracticeB1|PracticeResolver' \
    "$revision" -- game; then
  die "ordinary project references development room"
fi
suites=()
for name in examples sim editor playback room wave steps intercept exchange carry defense passage pull effort matched controls witness replay measures trial; do
  suites+=(-a "commitment/tests/test_$name.gd")
done
# Keep test writes away from the running preview. On Windows the local
# Godot wrapper maps this XDG directory to APPDATA for headless runs.
run_checked tests.log env XDG_DATA_HOME="$work/test-data" timeout 120 "$godot_bin" \
  --headless --path "$stage" -s res://addons/gdUnit4/bin/GdUnitCmdTool.gd \
  --ignoreHeadlessMode "${suites[@]}"
grep -F 'Overall Summary:' "$work/tests.log"
grep -Fq 'Executed test cases : (150/150)' "$work/tests.log" || die "expected 150 commitment cases"
grep -Fq 'Executed test suites: (20/20)' "$work/tests.log" || die "expected twenty commitment suites"
write_guide "$work/guide.txt"
for section in "Build 5 D2" "Ordinary Practice" "Evaluator only — read after play" \
    "Local evidence" "replay <attempt-directory>" "Compare fighters" "150 cases in 20 suites" \
    "Est. D and Est. F" "Continue, Revise or Stop" "Which route, if any, became possible?" \
    "If you missed, what do you think caused the miss?" \
    "What, if anything, would you change on another attempt?" \
    "If you stood still, did that feel like your choice?" \
    "If you tried an extra strike, was it worth the risk to you?"; do
  grep -Fq "$section" "$work/guide.txt" || die "missing guide section $section"
done
if sed '/Evaluator only/,$d' "$work/guide.txt" | grep -Ei 'Dexterity|Strength|21 free|D E F|pilot|seed'; then
  die "walkthrough before spoiler break"
fi
drive baseline capture "$work/base" --fixed-fps 30
drive alternate compare "$work/base" --fixed-fps 60
drive unfixed1 compare "$work/base"
drive unfixed2 compare "$work/base"
drive roundtrip replay "$work/base"
mkdir "$work/changed"
for file in start.json manifest.json window-0.json; do
  sed 's/"authority","[0-9a-f]*"/"authority","changed"/' "$work/base/$file" >"$work/changed/$file"
done
if env XDG_DATA_HOME="$work/data-negative" timeout 30 "$godot_bin" --headless --path "$stage" \
    -s "$driver" -- replay "$work/changed" >"$work/negative.log" 2>&1; then
  die "changed evidence replayed"
fi
grep -Fq "ordinal 0 authority" "$work/negative.log" || die "wrong first difference"
if grep -E '^(SCRIPT )?ERROR:' "$work/negative.log"; then die "negative replay script error"; fi
if [[ "$mode" == verify ]]; then exit 0; fi

require_clean
export_once() {
  "${editor[@]}" --headless --path "$stage" --export-debug "Windows Desktop" \
    "$bundle/Commitment.exe" >"$work/export.log" 2>&1
}
bundle="$work/bundle"
mkdir "$bundle"
rc=0
export_once || rc=$?
# Like scripts/export-godot.sh, retry a clean-cache crash only once.
# Windows Git Bash reports a segfault (139) after savepack on 4.7.2.
if [[ "$rc" == 134 || "$rc" == 139 ]]; then
  printf 'Godot export crashed (%s), retrying once in a fresh directory.\n' "$rc" >&2
  bundle="$work/retry"
  mkdir "$bundle"
  run_checked reimport.log env XDG_DATA_HOME="$work/import-data" "${editor[@]}" --headless --path "$stage" --import
  rc=0
  export_once || rc=$?
fi
if [[ "$rc" != 0 ]] || grep -E '^(SCRIPT )?ERROR:' "$work/export.log"; then
  tail -n 10 "$work/export.log" >&2
  die "export failed ($rc)"
fi
exe="$bundle/Commitment.exe"
[[ -s "$exe" ]] || die "missing embedded Windows executable"
grep -Fq 'Storing File: res://commitment/room.tscn' "$work/export.log" || die "room missing"
if grep -Eq 'Storing File: res://(main\.tscn|commitment/tests/|tools/play/)' "$work/export.log"; then
  die "unexpected scene or probe in practice export"
fi
mkdir "$bundle/licenses"
cp "$stage/assets/fonts/"{Inter,SourceSerif4}-OFL.txt "$stage/licenses/godot.txt" "$bundle/licenses/"
cp "$stage/addons/gdUnit4/LICENSE" "$bundle/licenses/gdUnit4-LICENSE.txt"
write_guide "$bundle/README.txt"

archive=commitment-b5-d2-windows-x64.zip
mkdir "$work/verified"
(
  cd "$bundle"
  if command -v zip >/dev/null; then
    zip -qr "$work/verified/$archive" .
  else
    "$(cygpath -u "$WINDIR")/System32/tar.exe" -a -cf "$work/verified/$archive" \
      Commitment.exe README.txt licenses
  fi
)
(
  cd "$work/verified"
  unzip -tq "$archive"
  sha256sum "$archive" >"$archive.sha256"
  sha256sum -c "$archive.sha256"
)
require_clean
destination="$out/b5-d2-$short"
[[ ! -e "$destination" ]] || die "retaining existing build at $destination"
mv "$work/verified" "$destination"
printf 'Verified archive: %s/%s\n' "$destination" "$archive"
