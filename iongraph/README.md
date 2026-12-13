# Vendored iongraph

`website/vendor/iongraph.js` and `website/vendor/iongraph.css` are **generated**.
Don't edit them by hand. They come from:

- `UPSTREAM`: the pinned commit of
  [mozilla-spidermonkey/iongraph](https://github.com/mozilla-spidermonkey/iongraph)
- `patches/`: the ZJIT-specific changes, applied in order with `git am`

The header of each generated file records the upstream commit and the patches
it was built from.

## Why we patch: `vNNN` vs `Name#NNN`

Ion prints an instruction reference as `Name#123`, and iongraph only makes
references in that form clickable. ZJIT's HIR prints references as `v123`
instead (for example, `GuardType v6, Fixnum`). Without the patch, ZJIT operands
aren't clickable and instruction numbers show without their `v`.

`patches/0001-*` makes both `Name#123` and `\bv123\b` clickable, keeps the
reference text as printed, and shows instruction numbers as `v123`. The
`data-ig-use` id is the number after `v`, which matches the `id` field ZJIT
emits in its iongraph JSON (`zjit/src/hir.rs`, `make_iongraph_instr`).

Upstream renders opcodes as DOM text, not HTML (since 1f1e78f, 2026-04-01).
So `website/server.rb` must **not** HTML-escape opcodes, or `#<Class:...>`
would show up as `#&lt;Class:...&gt;`.

## Rebuilding / upgrading

Requires git, node, and npm.

```bash
iongraph/update.sh                # rebuild from the pinned commit (should be a no-op)
iongraph/update.sh --latest       # move the pin to upstream main and rebuild
iongraph/update.sh --commit SHA   # move the pin to a specific commit
```

Then run the site locally (see the top-level README), compile something, and
check that the `vNNN` operands are clickable. Commit `iongraph/UPSTREAM` and
`website/vendor/iongraph.*` together.

The `update-iongraph` GitHub workflow runs `--latest` every week and opens a PR
if anything changed.

### When a patch stops applying

```bash
iongraph/update.sh --latest --keep   # prints the scratch checkout path on failure
cd /path/to/scratch/iongraph
git am --show-current-patch=diff     # resolve, then: git add -A && git am --continue
rm /path/to/tryzjit/iongraph/patches/*.patch
git format-patch --zero-commit --no-signature --no-stat -o /path/to/tryzjit/iongraph/patches <upstream-sha>
```

The build also checks that the `vNNN` handling made it into the minified
bundle. It fails if upstream moved the code and the patch applied without
taking effect.

## Ruby's standalone viewer

ruby/ruby ships its own copy at `tool/zjit_iongraph.html`, which
`tool/zjit_iongraph.rb` fills in by replacing `{{ IONJSON }}`. Generate it from
the same pin and patches:

```bash
iongraph/update.sh --ruby-html /path/to/ruby/tool/zjit_iongraph.html
```
