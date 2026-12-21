#!/usr/bin/env bash
# Focused checks for the public page and its Worker config (#1218, D-PAGE).
#
# The page carries no download, no server address and no link but the
# repository. The pattern list is tested against samples first, so a broken or
# vacuous pattern cannot pass the page silently.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SITE="${REPO_ROOT}/site"
REPO_URL=https://github.com/mattwwarren/isekai
PAGE="${SITE}/index.html"

fail() {
  printf 'test-site: %s\n' "$1" >&2
  exit 1
}

# Parallel arrays: LABELS[i] names PATTERNS[i].
LABELS=(
  "IPv4 address"
  "IPv6 address"
  "localhost"
  "websocket address"
  "host and port"
  "game connect flag"
  "download"
  "script or outside request"
)
PATTERNS=(
  '([0-9]{1,3}\.){3}[0-9]{1,3}'
  '([0-9a-f]{1,4}:){4,}[0-9a-f]{1,4}|[0-9a-f]{1,4}:[0-9a-f]{1,4}::|\[[0-9a-f]*:[0-9a-f:]+\]|(^|[^0-9a-z])(fe80|f[cd][0-9a-f]{2}):[0-9a-f:]'
  'localhost'
  'wss?://'
  '[a-z0-9-]+\.[a-z]{2,}:[0-9]{2,5}'
  '--(connect|oracle|server)'
  '/releases|/archive/|/zipball|/tarball|\.(zip|tar\.gz|tgz|apk|exe|dmg|msi|appimage|x86_64)([^a-z0-9]|$)|<a[^>]*[[:space:]]download([[:space:]=>]|$)'
  '<script|@import|url\(|http-equiv=.?refresh|<(img|iframe|object|embed|video|audio|source|form)([[:space:]>/]|$)'
)

# Succeeds if any pattern matches the sample. A grep error is a failure.
matches_any() {
  local sample="$1" pattern status
  for pattern in "${PATTERNS[@]}"; do
    status=0
    grep -qiE -e "${pattern}" <<<"${sample}" || status=$?
    [[ ${status} -lt 2 ]] || fail "grep failed on pattern: ${pattern}"
    [[ ${status} -ne 0 ]] || return 0
  done
  return 1
}

# Self-test, run first. Documentation addresses only.
for sample in \
  '203.0.113.5' \
  '2001:db8::1' \
  '[fd00::1]' \
  'localhost' \
  'ws://example.com' \
  'example.com:7777' \
  '--connect=<host>' \
  'https://github.com/o/r/releases' \
  '<a href="x" download>' \
  'isekai-linux.x86_64' \
  '<script src=x>'; do
  matches_any "${sample}" || fail "self-test: no pattern catches: ${sample}"
done
for sample in \
  'Godot 4.7.2' \
  'max-width:40rem; line-height:1.6' \
  'a:focus-visible::after { content: "" }' \
  "<a href=\"${REPO_URL}\">" \
  'There is nothing to download here.'; do
  ! matches_any "${sample}" || fail "self-test: a pattern rejects: ${sample}"
done

for name in index.html wrangler.jsonc .assetsignore; do
  [[ -f "${SITE}/${name}" ]] || fail "missing file site/${name}"
done

grep -qF "href=\"${REPO_URL}\"" "${PAGE}" || fail "site/index.html: no link to ${REPO_URL}"

for i in "${!PATTERNS[@]}"; do
  status=0
  hits="$(grep -niE -e "${PATTERNS[i]}" "${PAGE}")" || status=$?
  [[ ${status} -lt 2 ]] || fail "grep failed on pattern: ${PATTERNS[i]}"
  [[ ${status} -ne 0 ]] || fail "site/index.html: forbidden ${LABELS[i]}"$'\n'"${hits}"
done

# Link allowlist. This also enforces "no support link yet".
links="$(grep -oiE '(href|src|action)[[:space:]]*=[[:space:]]*[^[:space:]>]+' "${PAGE}" |
  grep -vxE 'href="#[A-Za-z][A-Za-z0-9_-]*"' |
  grep -vxF -- "href=\"${REPO_URL}\"" || true)"
[[ -z "${links}" ]] || fail "site/index.html: link not on the allowlist"$'\n'"${links}"
urls="$(grep -oiE "https?://[^\"' <>)]+" "${PAGE}" |
  sed -E 's/[.,]+$//' |
  grep -vxF -- "${REPO_URL}" || true)"
[[ -z "${urls}" ]] || fail "site/index.html: URL not on the allowlist"$'\n'"${urls}"

grep -q 'SUPPORT-LINK-SLOT' "${PAGE}" || fail "site/index.html: no SUPPORT-LINK-SLOT marker"
grep -qxE '[[:space:]]*<section id="support" hidden></section>' "${PAGE}" ||
  fail "site/index.html: the support section must be empty and hidden"

for line in 'wrangler.jsonc' '.wrangler' 'node_modules' '.env*'; do
  grep -qxF -- "${line}" "${SITE}/.assetsignore" || fail "site/.assetsignore: missing line ${line}"
done

python3 -I - "${SITE}" <<'PY'
import json, os, re, sys

site = sys.argv[1]
TOKEN = r'"(?:\\.|[^"\\])*"'


def strip(text, junk):
    return re.sub(f'({TOKEN})|{junk}', lambda m: m.group(1) or '', text, flags=re.S)


def check(ok, what):
    if not ok:
        sys.exit(f"test-site: wrangler.jsonc: {what}")


with open(os.path.join(site, "wrangler.jsonc"), encoding="utf-8") as fh:
    text = fh.read()
text = strip(text, r'//[^\n]*|/\*.*?\*/')  # comments, never inside strings
text = strip(text, r',(?=\s*[}\]])')  # trailing commas
config = json.loads(text)

keys = {"name", "compatibility_date", "workers_dev", "preview_urls", "assets", "routes"}
check(set(config) == keys, f"top-level keys must be exactly {sorted(keys)}")
check(config["name"] == "publiclibrary-isekai", "name")
check(
    re.fullmatch(r"\d{4}-\d{2}-\d{2}", str(config["compatibility_date"])),
    "compatibility_date",
)
check(config["workers_dev"] is False, "workers_dev must be false")
check(config["preview_urls"] is False, "preview_urls must be false")
check(config["assets"] == {"directory": "./"}, "assets")
check(os.path.isfile(os.path.join(site, "./", "index.html")), "assets directory has no index.html")
check(
    config["routes"] == [{"pattern": "isekai.publiclibrary.software", "custom_domain": True}],
    "routes",
)
PY

echo "site page tests passed"
