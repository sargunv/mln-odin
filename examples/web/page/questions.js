// What examples/web/check asks of the map, answered between the map worker's animation
// frames, which go on while a question waits:
//
// - "idle": the camera, once all that the view shows is loaded and drawn and the
//   camera hasn't moved for some frames;
// - "nextFrame": nothing, after the next animation frame;
// - "pixels": the next frame, which draws for it, as `{ width, height, data }` with
//   rows of RGBA from the top;
// - "panic": never, as the module panics.

// How many animation frames the camera stands still before the map is idle: past the
// start of any movement that the last input began.
const IDLE_FRAMES = 10;

export class Questions {
  #canvas;
  #post;
  #waiting = [];
  #camera = null;
  #stillFrames = 0;

  // `canvas` is the map's, and `post` takes `{ id, value }`, an answer, with what of it
  // is moved to the page rather than copied.
  constructor(canvas, post) {
    this.#canvas = canvas;
    this.#post = post;
  }

  get pending() {
    return this.#waiting.length > 0;
  }

  // `map` has the exports of main_js.odin.
  ask(map, { id, question }) {
    if (question === "panic") map.map_panic();
    if (question === "pixels") map.map_redraw();
    this.#waiting.push({ id, question });
  }

  cameraMoved(camera) {
    this.#camera = camera;
    this.#stillFrames = 0;
  }

  // Answers what the animation frame that just ran allows. The canvas holds what it
  // drew only until the browser gets to run again.
  answer(map, drew) {
    this.#stillFrames += 1;
    this.#waiting = this.#waiting.filter(({ id, question }) => {
      if (question === "idle") {
        if (this.#stillFrames < IDLE_FRAMES || !map.map_is_loaded()) return true;
        this.#post({ id, value: this.#camera }, []);
      } else if (question === "pixels") {
        if (!drew) return true;
        const value = this.#pixels();
        this.#post({ id, value }, [value.data.buffer]);
      } else {
        this.#post({ id }, []);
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
