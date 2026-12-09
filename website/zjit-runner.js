// Runs Ruby+ZJIT inside unkernel (Linux compiled to WebAssembly, emulating an
// aarch64 CPU for user programs). The Ruby binary is an ordinary static
// aarch64-linux-musl build of ruby/ruby, so ZJIT's real arm64 backend runs:
// side exits, invalidation and recompiles behave as they do on a server.
//
// The caller passes in unkernel's createKernel and MemoryFs (main.js loads
// them from browser/unkernel/, which browser/build.sh produces), so the same
// module also runs under unkernel's Node entry.

const SCRIPT_PATH = "/tmp/main.rb";
const RUBY = "/opt/zjit/ruby";

export class ZjitRunner {
  constructor({ createKernel, MemoryFs, rubyBytes, memoryMiB = 512, log = () => {} }) {
    this.createKernel = createKernel;
    this.MemoryFs = MemoryFs;
    this.rubyBytes = rubyBytes;
    this.memoryMiB = memoryMiB;
    this.log = log;
    this.vm = null;
    this.queue = Promise.resolve();
  }

  async boot() {
    if (this.vm) return this.vm;
    const rubyFs = new this.MemoryFs();
    rubyFs.writeFile("/ruby", this.rubyBytes, { mode: 0o755 });
    this.vm = await this.createKernel({
      mounts: { "/opt/zjit": rubyFs },
      memoryMiB: this.memoryMiB,
      log: this.log,
    });
    // Warm up: the first exec of a 12 MB binary pages it in over 9p.
    await this.vm.exec(RUBY, ["--disable-gems", "-e", "0"]);
    return this.vm;
  }

  // One run at a time: each run clears /tmp/zjit-iongraph-* before it starts.
  execute(code, { callThreshold = 2, timeoutSec = 20 } = {}) {
    const run = this.queue.then(() => this.#execute(code, callThreshold, timeoutSec));
    this.queue = run.catch(() => {});
    return run;
  }

  async #execute(code, callThreshold, timeoutSec) {
    const vm = await this.boot();
    const threshold = Math.max(1, Math.min(1000, parseInt(callThreshold, 10) || 2));

    await vm.exec("sh", ["-c", `rm -rf /tmp/zjit-iongraph-*; cat > ${SCRIPT_PATH}`], { input: code });

    const started = Date.now();
    const run = await vm.exec("timeout", [
      String(timeoutSec), RUBY, "--disable-gems",
      "--zjit", `--zjit-call-threshold=${threshold}`, "--zjit-dump-hir-iongraph",
      SCRIPT_PATH,
    ]);
    const elapsedMs = Date.now() - started;

    if (run.exitCode !== 0) {
      // busybox timeout execs Ruby, so a timeout shows up as Ruby dying of SIGTERM.
      const why = run.signal === 15 ? `\n(timed out after ${timeoutSec}s)`
        : run.signal ? `\n(killed by signal ${run.signal})` : "";
      return { error: `${run.stdout}${run.stderr}${why}`, stdout: run.stdout, stderr: run.stderr, elapsedMs };
    }

    // Each dump is one JSON document on one line; prefix it with its file name.
    const dump = await vm.exec("sh", ["-c",
      'for f in /tmp/zjit-iongraph-*/*.json; do [ -e "$f" ] || continue; printf "%s\\t" "${f##*/}"; cat "$f"; done']);

    const functions = parseDumps(dump.stdout);
    return { functions, version: 1, stdout: run.stdout, stderr: run.stderr, elapsedMs };
  }
}

// func_<name>.json is the first compile of an ISEQ; func_<name>_v<N>.json is
// its Nth version after a recompile. Upstream ZJIT writes every version to
// func_<name>.json, so a recompile overwrites it and only the last version
// shows; a small ZJIT change to --zjit-dump-hir-iongraph (keep later versions
// as _v<N>) makes all of them show up here as "(version N)".
export function parseDumps(text) {
  const entries = [];
  for (const line of text.split("\n")) {
    const tab = line.indexOf("\t");
    if (tab < 0) continue;
    const file = line.slice(0, tab);
    const func = JSON.parse(line.slice(tab + 1));
    const m = file.match(/^(func_.*?)(?:_v(\d+))?\.json$/);
    entries.push({ base: m ? m[1] : file, version: m && m[2] ? parseInt(m[2], 10) : 1, func });
  }

  const versions = new Map();
  for (const e of entries) versions.set(e.base, Math.max(versions.get(e.base) || 0, e.version));

  for (const e of entries) {
    if (versions.get(e.base) > 1) e.func.name = `${e.func.name} (version ${e.version})`;
  }

  const userFirst = (e) => (e.func.name.includes(SCRIPT_PATH) ? 0 : 1);
  const line = (e) => {
    const m = e.func.name.match(/:(\d+)/);
    return m ? parseInt(m[1], 10) : 0;
  };
  entries.sort((a, b) =>
    userFirst(a) - userFirst(b) || line(a) - line(b) || a.base.localeCompare(b.base) || a.version - b.version);

  return entries.map((e) => e.func);
}
