// What the engine imports in a browser: as the module `mln_web` the console, the event
// loop for its pump (web_js.odin, web_pump_js.odin), the browser's services
// (web_services.js) and the tile workers' Web Workers (web_tile_workers.js), and what the
// style package under it imports.

import { styleImports } from "../style/web.js";
import { fetchImports, glyphImports, imageImports, networkImports } from "./web_services.js";
import { tileWorkerImports } from "./web_tile_workers.js";

// For `imports` of sys/web/module.js's `start`.
//
// With the option `preloaded`, the engine looks for a response that the page fetched
// ahead, before it fetches a whole resource: `preloaded(url)` returns a promise of the
// `Response` for exactly `url`, at most once for each, or undefined. A promise that
// rejects is fetched again. A response is used as it is, whatever its status. Give
// options in a function of its own: `(module) => engineImports(module, { preloaded })`.
export function engineImports(module, options) {
  // support.Level: trace, debug, info, warn, error.
  const levels = [console.debug, console.debug, console.log, console.warn, console.error];
  let channel = null;
  // The pump's timeouts, by its `Pump_Timer`.
  const timers = [];
  const closeChannel = () => {
    if (!channel) return;
    channel.port1.onmessage = null;
    channel.port1.close();
    channel.port2.close();
    channel = null;
  };
  return {
    ...styleImports(module),
    mln_web: {
      ...fetchImports(module, options),
      ...networkImports(module),
      ...imageImports(module),
      ...glyphImports(module),
      ...tileWorkerImports(module),
      console_write: (level, text, size) => levels[level].call(console, module.text(text, size)),
      panic_set(text, size) {
        module.panicked = true;
        closeChannel();
        timers.forEach(clearTimeout);
        globalThis.mlnPanic = module.text(text, size);
      },
      pump_channel_open() {
        closeChannel();
        try {
          channel = new MessageChannel();
        } catch (error) {
          console.error("the pump has no MessageChannel:", error);
          return 0;
        }
        channel.port1.onmessage = () => module.exports.mln_js_pump_message();
        return 1;
      },
      pump_channel_close: closeChannel,
      pump_channel_post: () => channel.port2.postMessage(null),
      pump_timer_set(timer, milliseconds) {
        clearTimeout(timers[timer]);
        timers[timer] = setTimeout(() => module.exports.mln_js_pump_timer(timer), milliseconds);
      },
      pump_timer_clear: (timer) => clearTimeout(timers[timer]),
    },
  };
}
