import Yace from "./vendor/yace.min.js";
import tab from "./vendor/tab.js";

const DEBOUNCE_TIMEOUT_MS = 500;
const STORAGE_KEY = "iongraph-saved-code";
const DEFAULT_TEXT = `def one
  1
end

def two
  2
end

def test
  one + two
end

30.times do
  test
end
`;

function debounce(func, wait) {
  let timeout;
  return function executedFunction(...args) {
    clearTimeout(timeout);
    timeout = setTimeout(() => func(...args), wait);
  };
}

function loadCode() {
  const urlParams = new URLSearchParams(window.location.search);
  const codeFromUrl = urlParams.get("code");

  if (codeFromUrl) {
    try {
      return atob(codeFromUrl);
    } catch (e) {
      console.error("Failed to decode base64 code from URL:", e);
    }
  }

  const saved = localStorage.getItem(STORAGE_KEY);
  return saved !== null ? saved : DEFAULT_TEXT;
}

function saveShareUrl(code) {
  const url = new URL(window.location.origin + window.location.pathname);
  url.searchParams.set("code", btoa(code));
  document.getElementById("share-url").value = url.toString();
}

function highlighter(value) {
  return hljs.highlight(value, { language: "ruby" }).value;
}

const editor = new Yace("#editor-yace", {
  value: loadCode(),
  styles: { fontSize: "18px" },
  highlighter,
  plugins: [tab()],
  lineNumbers: true,
});

editor.textarea.spellcheck = false;

const IS_MAC = /Mac|iPhone|iPad/.test(navigator.platform);

editor.textarea.addEventListener("keydown", (e) => {
  e.stopPropagation();
  const modifier = IS_MAC ? e.metaKey : e.ctrlKey;
  if (modifier && e.key === "Enter") {
    e.preventDefault();
    executeCode(e);
  }
});

saveShareUrl(editor.value);

editor.textarea.addEventListener("input", debounce(() => {
  localStorage.setItem(STORAGE_KEY, editor.value);
  saveShareUrl(editor.value);
}, DEBOUNCE_TIMEOUT_MS));

function renderError(iongraphRoot, errorBox, error) {
  iongraphRoot.style.display = "none";
  errorBox.style.display = "block";
  errorBox.innerHTML = `
    <div class="compile-fail">
      <strong>Compilation Error:</strong>\n\n${error}
    </div>
  `;
}

function renderNoFunctions(iongraphRoot, errorBox) {
  iongraphRoot.style.display = "none";
  errorBox.style.display = "block";
  errorBox.innerHTML = `
    <div class="no-functions">
      <strong>No functions compiled to iongraph</strong><br><br>
      Try adding a function that gets called at least twice.
    </div>
  `;
}

function selectLastPass() {
  const graph = ui.graph;
  const passes = ui.func?.passes;
  if (graph && passes && passes.length > 0) {
    graph.switchPass(passes.length - 1);
    // The last pass is usually below the fold of the pass sidebar.
    const selected = graph.sidebarLinks?.[passes.length - 1];
    selected?.scrollIntoView({ block: "nearest" });
  }
}

const originalSwitchFunc = ui.switchFunc.bind(ui);
ui.switchFunc = function (func) {
  originalSwitchFunc(func);
  selectLastPass();
};

async function executeCode(e) {
  const code = editor.value;

  const callThresholdInput = document.getElementById("call-threshold");
  const parsed = parseInt(callThresholdInput.value, 10);
  const callThreshold = Number.isFinite(parsed) ? parsed : 2;

  try {
    const button = document.getElementById("execute-btn");
    button.disabled = true;
    let result;
    try {
      result = await runCode(code, callThreshold);
    } finally {
      button.disabled = false;
    }
    const iongraphRoot = document.getElementById("iongraph-root");
    const errorBox = document.getElementById("ui-error");
    iongraphRoot.style.display = "";
    errorBox.style.display = "none";

    if (result.error) {
      renderError(iongraphRoot, errorBox, result.error);
      return null;
    }

    if (result.functions && result.functions.length > 0) {
      ui.setIonJSON(result);
    } else {
      renderNoFunctions(iongraphRoot, errorBox);
    }

    return result;
  } catch (error) {
    alert(error);
    console.error("Error executing code:", error);
    return null;
  }
}

// Compile in the browser when we can: Ruby+ZJIT for aarch64 Linux runs under
// unkernel (Linux compiled to WebAssembly) in this page, so nothing goes to the
// server and ZJIT's real arm64 backend does the compiling. Otherwise (no JSPI,
// or browser/build.sh hasn't been run), fall back to POST /execute.
// ?server=1 forces the server.
async function readRuby(url) {
  const response = await fetch(url);
  if (!response.ok) throw new Error(`${url}: HTTP ${response.status}`);
  let bytes = new Uint8Array(await response.arrayBuffer());
  // Only gunzip if the server didn't already (Content-Encoding).
  if (bytes[0] === 0x1f && bytes[1] === 0x8b) {
    const stream = new Blob([bytes]).stream().pipeThrough(new DecompressionStream("gzip"));
    bytes = new Uint8Array(await new Response(stream).arrayBuffer());
  }
  return bytes;
}

function setStatus(text) {
  document.getElementById("vm-status").textContent = text;
}

async function startBrowserRunner() {
  if (new URLSearchParams(window.location.search).has("server")) {
    throw new Error("?server=1");
  }
  const { createKernel, MemoryFs, checkSupport } = await import("./browser/unkernel/web.mjs");
  const support = await checkSupport();
  if (!support.ok) throw new Error(support.problems.join("; "));
  const { ZjitRunner } = await import("./zjit-runner.js");
  setStatus("Downloading Ruby+ZJIT for aarch64 Linux...");
  const rubyBytes = await readRuby("browser/ruby.gz");
  setStatus("Booting Linux in this page (unkernel)...");
  const runner = new ZjitRunner({ createKernel, MemoryFs, rubyBytes });
  const started = performance.now();
  await runner.boot();
  setStatus(`Compiling in your browser: Linux and Ruby+ZJIT booted in ${((performance.now() - started) / 1000).toFixed(1)}s.`);
  return runner;
}

const browserRunner = startBrowserRunner().catch((error) => {
  console.info("Compiling on the server:", error);
  setStatus(`Compiling on the server (${error.message}).`);
  return null;
});

async function runCode(code, callThreshold) {
  const runner = await browserRunner;
  if (runner) {
    const result = await runner.execute(code, { callThreshold });
    if (result.elapsedMs !== undefined) {
      setStatus(`Compiled in your browser: Ruby ran for ${(result.elapsedMs / 1000).toFixed(2)}s on an emulated arm64 CPU.`);
    }
    document.getElementById("program-output").textContent =
      result.error ? "" : `${result.stdout || ""}${result.stderr || ""}`;
    return result;
  }
  const response = await fetch("/execute", {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ code, callThreshold }),
  });
  return await response.json();
}

function setupResizableGutter() {
  const gutter = document.getElementById("gutter");
  const leftPanel = document.getElementById("left-panel");
  const container = document.querySelector(".container");

  let isDragging = false;
  let lastEventType = null;

  const getClientX = (e) => e.touches ? e.touches[0].clientX : e.clientX;

  const startDrag = (e) => {
    if (e.type === "mousedown" && lastEventType === "touchstart") return;
    if (e.button !== undefined && e.button !== 0) return;

    lastEventType = e.type;
    isDragging = true;
    document.body.style.cursor = "col-resize";
    document.body.style.userSelect = "none";
    e.preventDefault();
  };

  const drag = (e) => {
    if (!isDragging) return;
    if (e.type === "mousemove" && lastEventType === "touchstart") return;

    const containerRect = container.getBoundingClientRect();
    const newWidth = getClientX(e) - containerRect.left;
    const minWidth = 200;
    const maxWidth = containerRect.width - 200;
    const clampedWidth = Math.max(minWidth, Math.min(newWidth, maxWidth));

    leftPanel.style.flex = "0 0 auto";
    leftPanel.style.width = `${clampedWidth}px`;
    e.preventDefault();
  };

  const stopDragging = (e) => {
    if (!isDragging) return;
    if (e.type === "mouseup" && lastEventType === "touchstart") return;

    isDragging = false;
    document.body.style.cursor = "";
    document.body.style.userSelect = "";
  };

  gutter.addEventListener("mousedown", startDrag);
  document.addEventListener("mousemove", drag);
  document.addEventListener("mouseup", stopDragging);
  document.addEventListener("mouseleave", stopDragging);

  gutter.addEventListener("touchstart", startDrag, { passive: false });
  document.addEventListener("touchmove", drag, { passive: false });
  document.addEventListener("touchend", stopDragging);
  document.addEventListener("touchcancel", stopDragging);
}

window.addEventListener("DOMContentLoaded", () => {
  document.getElementById("execute-btn").addEventListener("click", executeCode);
  setupResizableGutter();

  const shareUrl = document.getElementById("share-url");
  shareUrl.addEventListener("click", () => shareUrl.select());
});
