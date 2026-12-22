import { ConsoleStdout, File, OpenFile, WASI } from "@bjorn3/browser_wasi_shim";
import { instantiate } from "./generated/instantiate.js";
import module from "./generated/App.wasm";

let ready;

function boot() {
  ready ??= (async () => {
    const wasi = new WASI([], [], [
      new OpenFile(new File([])),
      ConsoleStdout.lineBuffered(console.log),
      ConsoleStdout.lineBuffered(console.error),
    ]);
    wasi.setInstance = (instance) => { wasi.inst = instance; };
    await instantiate({ module, wasi });
  })();
  return ready;
}

async function handle(event, ...args) {
  await boot();
  return globalThis.__swiftWorker[event](...args);
}

export default {
  fetch: (request, env, context) => handle("fetch", request, env, context),
  queue: (batch, env, context) => handle("queue", batch, env, context),
  scheduled: (event, env, context) => handle("scheduled", event, env, context),
};
