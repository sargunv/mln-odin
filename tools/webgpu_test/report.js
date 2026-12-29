// What the Web Workers of webgpu_test and webgl2_test tell of their checks.

export class Report {
  #lines = [];
  #ran = 0;
  #failed = 0;

  // A check ended, with an error's text or none.
  ended(name, error, milliseconds) {
    this.#ran += 1;
    if (error) this.#failed += 1;
    const took = milliseconds === undefined ? "" : ` (${milliseconds.toFixed(1)} ms)`;
    this.#lines.push(`${error ? "FAIL" : "PASS"} ${name}${took}`);
    if (error) this.#lines.push(`     ${error}`);
  }

  // The last check, that the module holds no JavaScript value once its maps are gone.
  endedHolding({ objects }) {
    const held = objects.filter((object) => object !== null);
    this.ended(
      "frees every JavaScript value that the backends held",
      held.map((object) => object.constructor.name).join(", "),
    );
  }

  get counts() {
    return { lines: this.#lines, ran: this.#ran, failed: this.#failed };
  }
}

export function base64(bytes) {
  let text = "";
  for (let at = 0; at < bytes.length; at += 0x8000) text += String.fromCharCode(...bytes.subarray(at, at + 0x8000));
  return btoa(text);
}
