import { abortIsolate, DurableObject, WorkerEntrypoint, WorkflowEntrypoint } from "cloudflare:workers";
// Not by its name, because an older wrangler does not have `tracing` and would not start.
import * as runtime from "cloudflare:workers";
import { connect as connectTo } from "cloudflare:sockets";
import { ConsoleStdout, File, OpenFile, WASI } from "@bjorn3/browser_wasi_shim";
import { instantiate } from "./instantiate.js";
import module from "./App.wasm";

const tracing = runtime.tracing?.withActiveSpan && {
  startSpan: (name) => runtime.tracing.startSpan(name),
  // A function that runs `run` while the span is active. The runtime refuses that if another request resumed the task. It has
  // to run even so, or it would wait forever.
  bind: (span, run) => () => {
    let started = false;
    try {
      runtime.tracing.withActiveSpan(span, () => { started = true; run(); });
    } catch (error) {
      if (started) throw error;
      run();
    }
  },
  // A promise that goes on in the context in which it was made, not in that of the one who waits for it.
  exit: () => {
    let open, resume;
    new Promise((resolve) => { open = resolve; }).then((nothing) => resume(nothing));
    return Object.assign(new Promise(() => {}), { then(resolve) { resume = resolve; open(); return this; } });
  },
};
// `version` is the one that `Worker.main` expects. Raise both when this file and the Swift code must change together.
globalThis.__swiftRuntime = { version: 1, connect: connectTo, tracing };

// An instance that trapped, or that a JavaScript error went through, never works again. This ends the isolate with it, so
// that the next request starts in a new one. The other requests of the isolate fail too, but they would hang otherwise.
function guard(instance, { _swift: swift }) {
  const exports = { ...instance.exports };
  for (const [name, value] of Object.entries(exports)) {
    if (typeof value !== "function") continue;
    exports[name] = (...values) => {
      try {
        return value(...values);
      } catch (error) {
        // JavaScriptKit leaves an `async` main with this one.
        if (!(error instanceof swift.UnsafeEventLoopYield)) {
          console.error(error);
          abortIsolate("Swift stopped");
        }
        throw error;
      }
    };
  }
  return { exports };
}

// Runs `start` once, and again only if it failed.
function once(start) {
  let result;
  return () => result ??= start().catch((error) => {
    result = undefined;
    throw error;
  });
}

const boot = once(async () => {
  const wasi = new WASI([], [], [
    new OpenFile(new File([])),
    ConsoleStdout.lineBuffered(console.log),
    ConsoleStdout.lineBuffered(console.error),
  ]);
  wasi.setInstance = (instance) => { wasi.inst = instance; };
  await instantiate({ module, wasi, instrumentInstance: guard });
});

async function handle(event, ...args) {
  await boot();
  return globalThis.__swiftWorker[event](...args);
}

const transact = (storage, body) =>
  storage.transactionSync(() => {
    const error = body();
    if (error) throw error;
  });

// Other Workers can call only the methods whose names are given here.
const reserved = ["constructor", "dup", "connect", "fetch", "alarm", "webSocketMessage", "webSocketClose", "webSocketError"];
function expose(type, methods, call) {
  for (const method of methods) {
    if (reserved.includes(method)) throw new Error(`"${method}" cannot be the name of a method for RPC`);
    Object.defineProperty(type.prototype, method, { value(...values) { return call(this, method, values); } });
  }
  return type;
}

export function entrypoint(name, methods) {
  return expose(class extends WorkerEntrypoint {}, methods, ({ env, ctx }, method, values) => handle("rpc", name, method, values, env, ctx));
}

export function durableObject(name, methods = []) {
  const start = Symbol("start");
  const type = class extends DurableObject {
    [start] = once(async () => {
      await boot();
      return globalThis.__swiftWorker.durableObject(name, this.ctx, this.env, transact);
    });

    async fetch(request) {
      return (await this[start]()).fetch(request);
    }

    async alarm(info) {
      await (await this[start]()).alarm(info);
    }

    async webSocketMessage(socket, message) {
      await (await this[start]()).webSocketMessage(socket, message);
    }

    async webSocketClose(socket, code, reason, wasClean) {
      await (await this[start]()).webSocketClose(socket, code, reason, wasClean);
    }

    async webSocketError(socket, error) {
      await (await this[start]()).webSocketError(socket, error);
    }
  };
  return expose(type, methods, async (object, method, values) => (await object[start]()).rpc(method, values));
}

export function workflow(name) {
  return class extends WorkflowEntrypoint {
    async run(event, step) {
      await boot();
      return globalThis.__swiftWorker.workflow(name, event, step, this.env);
    }
  };
}

// Not in the default export. The runtime refuses the connections of a Worker without this handler, but one that is there and
// throws looks to the client like an answer without a text.
export const connect = (socket, env, context) => handle("connect", socket, env, context);

export default {
  fetch: (request, env, context) => handle("fetch", request, env, context),
  queue: (batch, env, context) => handle("queue", batch, env, context),
  scheduled: (event, env, context) => handle("scheduled", event, env, context),
  email: (message, env, context) => handle("email", message, env, context),
  tail: (events, env, context) => handle("tail", events, env, context),
};
