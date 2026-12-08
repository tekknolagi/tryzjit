#!/usr/bin/env bash
# Builds what the in-browser runner (website/zjit-runner.js) needs, into
# website/browser/ by default:
#
#   ruby.gz    ruby/ruby at RUBY_REVISION, cross-compiled with ZJIT as a static
#              aarch64-linux-musl binary, stripped and gzipped
#   unkernel/  the unkernel npm package's browser build: Linux compiled to
#              WebAssembly, which runs that aarch64 binary in the page
#
# Needs only Nix: the script re-runs itself inside a pinned nixpkgs with the
# cross toolchain. The Dockerfile's browser stage runs it the same way.
#
# Usage: browser/build.sh RUBY_REVISION [OUT_DIR]
set -euo pipefail

NIXPKGS=github:NixOS/nixpkgs/e713fda5ec9fad59317d86214b1ee646a11896ea
RUST_VERSION=1.85
TARGET=aarch64-unknown-linux-musl
UNKERNEL_VERSION=0.3.0-261130-3ef745b
UNKERNEL_SHA512=ba4819aabbe45c2aba675bc4c7573a95bc667bc0fcee9bdb4c711767d7803ea9258361a4a00ea3a22d8807276857fd99e0c818c0f20957cb8e418dc5c032c83c

if [ -z "${BROWSER_BUILD_REVISION:-}" ]; then
  # Arguments travel in the environment: they don't survive `nix shell --command` reliably.
  export BROWSER_BUILD_REVISION=${1:?usage: browser/build.sh RUBY_REVISION [OUT_DIR]}
  BROWSER_BUILD_OUT=${2:-$(dirname "$0")/../website/browser}
  mkdir -p "$BROWSER_BUILD_OUT"
  BROWSER_BUILD_OUT=$(cd "$BROWSER_BUILD_OUT" && pwd)
  export BROWSER_BUILD_OUT
  exec nix --extra-experimental-features 'nix-command flakes' shell \
    "$NIXPKGS#pkgsCross.aarch64-multiplatform-musl.stdenv.cc" \
    "$NIXPKGS#"{gcc,rustup,ruby,autoconf,gnumake,bison,git,curl,gnutar,gzip,coreutils,cacert} \
    --command bash "$0"
fi

revision=$BROWSER_BUILD_REVISION
out=$BROWSER_BUILD_OUT
work=${BROWSER_BUILD_DIR:-$(mktemp -d)}
export SSL_CERT_FILE=${SSL_CERT_FILE:-$(dirname "$(command -v curl)")/../etc/ssl/certs/ca-bundle.crt}

# unkernel, pinned and checked against npm's published integrity (sha512)
curl -fsSL -o "$work/unkernel.tgz" "https://registry.npmjs.org/unkernel/-/unkernel-$UNKERNEL_VERSION.tgz"
echo "$UNKERNEL_SHA512  $work/unkernel.tgz" | sha512sum -c -
rm -rf "$work/package" "$out/unkernel"
tar -xzf "$work/unkernel.tgz" -C "$work"
mkdir -p "$out/unkernel/_chunks"
cp "$work"/package/dist/{web.mjs,unkernel.wasm} "$out/unkernel/"
cp "$work"/package/dist/_chunks/{core.mjs,client.mjs,rolldown-runtime.mjs,vk-host.mjs,vk-shader.mjs} "$out/unkernel/_chunks/"
cp "$work"/package/{LICENSE,LICENSE-MIT,THIRD-PARTY.md,package.json} "$out/unkernel/"

# Rust with the aarch64 musl std
export RUSTUP_HOME=$work/rustup CARGO_HOME=$work/cargo
rustup toolchain install "$RUST_VERSION" --profile minimal --target "$TARGET"
export RUSTUP_TOOLCHAIN=$RUST_VERSION

# ruby/ruby, cross-compiled. Upstream needs no changes: an explicit
# --enable-zjit skips configure's "no JIT when cross-compiling" default, and
# rustc_flags hands rustc the target.
if [ ! -d "$work/ruby/.git" ]; then
  git init -q "$work/ruby"
  git -C "$work/ruby" remote add origin https://github.com/ruby/ruby.git
fi
git -C "$work/ruby" fetch -q --depth=1 origin "$revision"
git -C "$work/ruby" reset -q --hard FETCH_HEAD
(cd "$work/ruby" && ./autogen.sh)
mkdir -p "$work/build"
cd "$work/build"
# An explicit --build makes configure know it is cross-compiling early enough
# to build dump_ast for the build machine.
../ruby/configure -q --build="$(../ruby/tool/config.guess)" --host="$TARGET" --target="$TARGET" \
  --prefix=/opt/ruby --enable-zjit --disable-yjit --disable-install-doc \
  --disable-shared --with-static-linked-ext --with-baseruby="$(command -v ruby)" \
  rustc_flags="--target=$TARGET" LDFLAGS=-static
make -sj"$(nproc)"
"$TARGET-strip" -o ruby.stripped ruby
gzip -9 -c ruby.stripped > "$out/ruby.gz"
echo "$revision" > "$out/RUBY_REVISION"

echo "Built $out/ruby.gz ($(wc -c < "$out/ruby.gz") bytes) and $out/unkernel/"
