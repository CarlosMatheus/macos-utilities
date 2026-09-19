(function(root) {
  const levels = Object.freeze([0,12,25,50,100]);
  const valid = value => Number.isInteger(value) && levels.includes(value);
  const label = value => value === 0 ? 'Off' : value + '%';
  const validResult = result => result?.ok === true && result.brightnessVerified === true &&
    result.brightness?.min === 0 && result.brightness?.max === 100 && result.brightness?.steps === 5 && valid(result.brightness.value);
  const Writer = typeof module !== 'undefined' ? require('./scheduler.js').DebouncedWriter : root.DebouncedWriter;

  class BrightnessControl {
    constructor(read, write, onState, delay = 350) {
      Object.assign(this, {read, write, onState, value:null, confirmed:null, phase:'initial', error:null});
      this.writer = new Writer(async value => {
        const result = await this.write(value);
        return !result?.ok ? result || {ok:false,code:'helper'} :
          validResult(result) && result.brightness.value === value ? result : {ok:false,code:'brightness_unconfirmed'};
      }, (phase, result) => {
        this.phase = phase;
        this.error = result.code || null;
        if (phase === 'applied') this.confirmed = this.value = result.hex;
        if (phase === 'error') this.confirmed = null;
        this.onState(this);
      }, () => {}, delay);
    }
    get busy() { return ['reading','waiting','applying'].includes(this.phase); }
    async load() {
      if (this.busy) return;
      this.phase = 'reading'; this.error = null; this.onState(this);
      let result;
      try { result = await this.read(); } catch { result = {ok:false,code:'helper'}; }
      if (validResult(result)) {
        this.value = this.confirmed = result.brightness.value;
        this.phase = 'ready';
      } else {
        this.value = this.confirmed = null;
        this.error = result?.code || 'brightness_unavailable';
        this.phase = 'error';
      }
      this.onState(this);
    }
    select(value) {
      if (!valid(value) || this.value === null || this.phase === 'reading') return false;
      this.value = value;
      // A physical button can change brightness outside this app. Never skip
      // a deliberate user choice based on a stale local cache.
      this.writer.schedule(value, true);
      return true;
    }
  }
  const api = {levels, valid, label, validResult, BrightnessControl};
  if (typeof module !== 'undefined') module.exports = api;
  else root.KeyboardBrightness = api;
})(typeof window !== 'undefined' ? window : globalThis);
