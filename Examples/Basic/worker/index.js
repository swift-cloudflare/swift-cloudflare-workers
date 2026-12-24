import { DurableObject, WorkflowEntrypoint } from "cloudflare:workers";
import { connect } from "cloudflare:sockets";
import { ConsoleStdout, File, OpenFile, WASI } from "@bjorn3/browser_wasi_shim";
import { instantiate } from "./generated/instantiate.js";
import module from "./generated/App.wasm";

globalThis.__swiftRuntime = { connect };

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

const transact = (storage, body) =>
  storage.transactionSync(() => {
    const error = body();
    if (error) throw error;
  });

function durableObject(name) {
  return class extends DurableObject {
    #instance;

    #start() {
      this.#instance ??= boot().then(() => globalThis.__swiftWorker.durableObject(name, this.ctx, this.env, transact));
      return this.#instance;
    }

    async fetch(request) {
      return (await this.#start()).fetch(request);
    }

    async alarm(info) {
      await (await this.#start()).alarm(info);
    }

    async webSocketMessage(socket, message) {
      await (await this.#start()).webSocketMessage(socket, message);
    }

    async webSocketClose(socket, code, reason, wasClean) {
      await (await this.#start()).webSocketClose(socket, code, reason, wasClean);
    }

    async webSocketError(socket, error) {
      await (await this.#start()).webSocketError(socket, error);
    }
  };
}

function workflow(name) {
  return class extends WorkflowEntrypoint {
    async run(event, step) {
      await boot();
      return globalThis.__swiftWorker.workflow(name, event, step, this.env);
    }
  };
}

export const Counter = durableObject("Counter");
export const Signup = workflow("Signup");

export default {
  fetch: (request, env, context) => handle("fetch", request, env, context),
  queue: (batch, env, context) => handle("queue", batch, env, context),
  scheduled: (event, env, context) => handle("scheduled", event, env, context),
  email: (message, env, context) => handle("email", message, env, context),
  tail: (events, env, context) => handle("tail", events, env, context),
};
