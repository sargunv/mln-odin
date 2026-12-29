// What the engine imports in a browser, as the module `mln_web`: the console, and
// the event loop for its pump (web_js.odin, web_pump_js.odin).

import { styleImports } from "../style/web.js";

// For `imports` of sys/web/module.js's `start`.
export function engineImports(module) {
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
      console_write: (level, text, size) => levels[level].call(console, module.text(text, size)),
      panic_set(text, size) {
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
