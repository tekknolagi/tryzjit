#!/usr/bin/env bash
# Rebuild website/vendor/iongraph.{js,css} from pinned upstream iongraph plus
# the patches in iongraph/patches/. See iongraph/README.md.
#
# Usage:
#   iongraph/update.sh                 rebuild from the commit pinned in iongraph/UPSTREAM
#   iongraph/update.sh --latest        bump the pin to upstream's default branch, then rebuild
#   iongraph/update.sh --commit SHA    bump the pin to SHA, then rebuild
#   iongraph/update.sh --ruby-html PATH
#                                      also write the standalone HTML template that
#                                      ruby/ruby's tool/zjit_iongraph.rb uses
#   iongraph/update.sh --keep          keep the scratch checkout (for fixing patches)
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
UPSTREAM_FILE="$ROOT/iongraph/UPSTREAM"
PATCH_DIR="$ROOT/iongraph/patches"
VENDOR_DIR="$ROOT/website/vendor"

# shellcheck source=/dev/null
source "$UPSTREAM_FILE"

new_commit=""
ruby_html=""
keep=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --latest) new_commit="HEAD"; shift ;;
    --commit) new_commit="$2"; shift 2 ;;
    --ruby-html) ruby_html="$(cd "$(dirname "$2")" && pwd)/$(basename "$2")"; shift 2 ;;
    --keep) keep=1; shift ;;
    -h|--help) sed -n '2,13p' "$0"; exit 0 ;;
    *) echo "unknown argument: $1" >&2; exit 2 ;;
  esac
done

work="$(mktemp -d)"
if [[ $keep -eq 0 ]]; then
  trap 'rm -rf "$work"' EXIT
fi
src="$work/iongraph"

echo "Cloning $IONGRAPH_REPO..."
git clone --quiet "$IONGRAPH_REPO" "$src"
if [[ -n "$new_commit" ]]; then
  IONGRAPH_COMMIT="$(git -C "$src" rev-parse --verify "$new_commit^{commit}")"
fi
git -C "$src" checkout --quiet --detach "$IONGRAPH_COMMIT"
upstream_desc="$(git -C "$src" log -1 --format='%h %cs %s')"
echo "Upstream: $upstream_desc"

shopt -s nullglob
patches=("$PATCH_DIR"/*.patch)
if [[ ${#patches[@]} -gt 0 ]]; then
  echo "Applying ${#patches[@]} patch(es)..."
  if ! GIT_COMMITTER_NAME=tryzjit GIT_COMMITTER_EMAIL=tryzjit@localhost \
       git -C "$src" am --quiet --3way "${patches[@]}"; then
    cat >&2 <<EOF

A patch no longer applies to upstream $IONGRAPH_COMMIT.
To fix it, rerun with --keep (plus the same --latest/--commit flag), then in the
scratch checkout printed below:
  git am --show-current-patch=diff   # see what failed
  # resolve conflicts, then: git add -A && git am --continue
  git format-patch --zero-commit --no-signature --no-stat -o "$PATCH_DIR" $IONGRAPH_COMMIT
(delete the old files in $PATCH_DIR first), and rerun this script.
Scratch checkout: $src
EOF
    exit 1
  fi
fi

echo "Building..."
(cd "$src" && npm ci --silent --no-audit --no-fund && npm run --silent build-www >/dev/null)
dist="$src/dist-www"

# The vNNN patch must survive into the minified bundle. If this fails, the
# patch applied but got lost, e.g. because upstream moved the code.
if ! grep -qF 'v(\d+)\b' "$dist/main.standalone.js"; then
  echo "error: built iongraph does not handle vNNN instruction references" >&2
  exit 1
fi

patch_names=""
for p in "${patches[@]}"; do patch_names+="    iongraph/patches/$(basename "$p")"$'\n'; done
header="iongraph, Copyright Mozilla, licensed under the Mozilla Public License 2.0.
GENERATED FILE, DO NOT EDIT. Regenerate with iongraph/update.sh.
  upstream: $IONGRAPH_REPO
  commit:   $upstream_desc
            $IONGRAPH_COMMIT
  patches:
${patch_names}"

{ printf '/*\n%s*/\n' "$header"; cat "$dist/main.standalone.js"; } > "$VENDOR_DIR/iongraph.js"
{ printf '/*\n%s*/\n' "$header"; cat "$dist/style.css"; printf '\n'; cat "$dist/standalone.css"; } > "$VENDOR_DIR/iongraph.css"
echo "Wrote website/vendor/iongraph.js and website/vendor/iongraph.css"

if [[ -n "$ruby_html" ]]; then
  { printf '<!--\n%s-->\n' "$header"; cat "$dist/standalone.html"; } > "$ruby_html"
  echo "Wrote $ruby_html"
fi

# Record the pin last, so a failed build leaves it unchanged.
cat > "$UPSTREAM_FILE" <<EOF
# Pinned upstream iongraph. Updated by iongraph/update.sh; see iongraph/README.md.
IONGRAPH_REPO=$IONGRAPH_REPO
IONGRAPH_COMMIT=$IONGRAPH_COMMIT
EOF
