// The times of the frames that the page shows with `debug`.

// How many frames the numbers are of, and how often the page shows them, in milliseconds.
const SHOWN = 120;
const EVERY = 250;
// How many of the display's intervals tell its refresh rate.
const PROBED = 24;

const sorted = (values) => values.toSorted((a, b) => a - b);

export class FrameTimes {
  #show;
  #timer;
  #intervals = [];
  #took = [];
  #refresh; // The display's interval, once it is known.

  // `show(text)` gets the numbers' text, not more often than `EVERY`.
  constructor(show) {
    this.#show = show;
  }

  // Finds the display's refresh rate, which another display changes.
  probe() {
    const times = [];
    const next = (time) => {
      times.push(time);
      if (times.length <= PROBED) requestAnimationFrame(next);
      else this.#refresh = sorted(times.slice(1).map((time, i) => time - times[i]))[PROBED >> 1];
    };
    requestAnimationFrame(next);
  }

  // A frame drawn `interval` after the one before it, which took `took` of the page's
  // thread, both in milliseconds.
  add(interval, took) {
    this.#intervals.push(interval);
    this.#took.push(took);
    if (this.#intervals.length > SHOWN) {
      this.#intervals.shift();
      this.#took.shift();
    }
    this.#timer ??= setTimeout(() => {
      this.#timer = undefined;
      this.#show(this.#text());
    }, EVERY);
  }

  #text() {
    const of = (values) => {
      const all = sorted(values);
      const at = (share) => all[Math.ceil(share * all.length) - 1].toFixed(1);
      return `${at(0.5)} ms, 95% within ${at(0.95)}, at most ${at(1)}`;
    };
    // A frame that missed a refresh of the display.
    const late = this.#refresh === undefined ? 25 : 1.5 * this.#refresh;
    const hitches = this.#intervals.filter((interval) => interval > late).length;
    return `A frame every ${of(this.#intervals)}, ${hitches} of ${this.#intervals.length} late; one takes ${of(this.#took)}`;
  }
}
