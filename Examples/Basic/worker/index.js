import { durableObject, entrypoint, workflow } from "./generated/worker.js";

export { default } from "./generated/worker.js";

// The names are those of `durableObjects`, `workflows` and `rpc` in Swift.
export const Counter = durableObject("Counter", ["add", "describe"]);
export const Tools = entrypoint("Tools", ["echo", "fail", "unknown"]);
export const Signup = workflow("Signup");
