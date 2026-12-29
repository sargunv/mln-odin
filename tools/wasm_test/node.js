// Runs the checks of checks.js in Node, on the module at the path it is given:
//
//   node node.js <module.wasm>

import { readFile } from "node:fs/promises";

import { run } from "./checks.js";

const print = console.log.bind(console);
const bytes = await readFile(process.argv[2]);
const { ran, failed } = await run(() => bytes, print);
print(`${ran - failed} checks of ${ran} passed in Node ${process.versions.node}`);
process.exitCode = failed === 0 ? 0 : 1;
