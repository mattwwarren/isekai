#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
runtime_root="$repo_root/game/contract"

mkdir -p \
	"$runtime_root/schema" \
	"$runtime_root/motifs" \
	"$runtime_root/personas" \
	"$runtime_root/origins" \
	"$runtime_root/marks" \
	"$runtime_root/fixtures/backlash/valid"
cp "$repo_root/contract/schema/common.json" "$runtime_root/schema/common.json"
cp "$repo_root/contract/schema/backlash.json" "$runtime_root/schema/backlash.json"
cp "$repo_root/contract/motifs/shipped.json" "$runtime_root/motifs/shipped.json"
cp "$repo_root/contract/personas/shipped.json" "$runtime_root/personas/shipped.json"
cp "$repo_root/contract/origins/shipped.json" "$runtime_root/origins/shipped.json"
cp "$repo_root/contract/marks/shipped.json" "$runtime_root/marks/shipped.json"
cp "$repo_root"/contract/fixtures/backlash/valid/*.json \
	"$runtime_root/fixtures/backlash/valid/"
