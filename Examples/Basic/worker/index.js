import worker, { connect, durableObject, entrypoint, workflow } from "./generated/worker.js";

// Without `Worker.connect` in Swift, write `export { default } from "./generated/worker.js";` instead.
export default { ...worker, connect };

// The names are those of `durableObjects`, `workflows` and `rpc` in Swift.
export const Counter = durableObject("Counter", ["add", "describe"]);
export const Tools = entrypoint("Tools", ["echo", "fail", "unknown"]);
export const Signup = workflow("Signup");
