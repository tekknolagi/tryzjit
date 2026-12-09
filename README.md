# tryzjit

## Running locally

Running tryzjit requires having a version of Ruby with ZJIT support as well as
the `--zjit-dump-hir-iongraph` flag available. Ensure that your executable
`ruby` points to one.

```bash
ruby website/server.rb
```

## Running with Docker

```bash
docker build -t tryzjit .
```

```bash
docker run -i -t -p 8081:8081 tryzjit
```

## Compiling in the browser

When it can, the page compiles your code in the browser instead of on the
server. `browser/build.sh` cross-compiles ruby/ruby (at the Dockerfile's
`RUBY_REVISION`) as a static aarch64-linux-musl binary with ZJIT. The page
runs that binary under [unkernel](https://github.com/pithings/unkernel), a
Linux kernel compiled to WebAssembly that emulates an aarch64 CPU for user
programs. Because ZJIT's real arm64 backend runs, side exits, invalidation and
recompiles happen just as they do on the server.

The Docker build does this in its `browser` stage. To try it locally (needs
Nix), run:

```bash
browser/build.sh "$(grep -m1 '^ENV RUBY_REVISION=' Dockerfile | cut -d= -f2)"
ruby website/server.rb
```

This writes `website/browser/` (gitignored). It needs a browser with JSPI:
Chrome/Edge 137+, Firefox 153+, or Safari 27+. Without JSPI or
`website/browser/`, the page falls back to `POST /execute`. `?server=1` forces
the server.

Limits: there is no stdlib in the guest (`--disable-gems`), so `require`
beyond core fails. Runs time out after 20 seconds. unkernel's kernel
(`unkernel.wasm`) is GPL-2.0; the rest of the package is MIT.
