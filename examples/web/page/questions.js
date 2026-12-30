// What examples/web/check asks of the map, answered between its animation frames:
//
// - "idle", once all that the view shows is loaded and drawn and the map wants no more
//   frames, as for its movement, the labels' fades, or terrain that it drapes over several
//   frames;
// - "nextFrame", after the next animation frame;
// - "pixels", with the next frame, which draws for it, as `{ width, height, data }` with
//   rows of RGBA from the top;
// - "panic", never, as the module panics.
export class Questions {
  #canvas;
  #waiting = [];
  #stopped; // The error, once the map stopped.

  // `canvas` is what the map draws on.
  constructor(canvas) {
    this.#canvas = canvas;
  }

  // Resolves to the answer, and rejects when the map stops before that.
  ask(question) {
    return new Promise((resolve, reject) => {
      if (this.#stopped) throw this.#stopped;
      this.#waiting.push({ question, resolve, reject });
    });
  }

  stop(error) {
    this.#stopped = error;
    for (const { reject } of this.#waiting.splice(0)) reject(error);
  }

  // Whether a question waits for an animation frame that the map may not want. The map's
  // own frames go on until it is idle.
  get wantFrame() {
    return this.#waiting.some(({ question }) => question !== "idle");
  }

  // Answers what the animation frame that just ran allows, given main_js.odin's exports and
  // whether it drew. The canvas holds what it drew only until the browser gets to run again.
  answerFrame(map, drew) {
    this.#waiting = this.#waiting.filter(({ question, resolve }) => {
      if (question === "idle") {
        if (map.map_next_frame() >= 0 || !map.map_is_loaded()) return true;
        resolve();
      } else if (question === "pixels") {
        if (!drew) return true;
        resolve(this.#pixels());
      } else {
        resolve();
      }
      return false;
    });
  }

  #pixels() {
    const { width, height } = this.#canvas;
    const copy = new OffscreenCanvas(width, height).getContext("2d");
    copy.drawImage(this.#canvas, 0, 0);
    return { width, height, data: copy.getImageData(0, 0, width, height).data };
  }
}
