(function(root) {
  // Legacy manual-save controller, retained for regression tests only. It is
  // not loaded by today's UI; settled edits now persist through autosave.js.
  // Flash writes are always explicit. Cancelling the debounce also invalidates
  // stale preview status; wait for an in-flight preview before starting a save.
  class KeyboardSaver {
    constructor(writer, send, onState) {
      Object.assign(this, {writer, send, onState, busy: false, savedHex: null, savedTimers: null});
    }
    async save(hex, timers = null) {
      if (this.busy) return {ok:false, code:'busy'};
      const requested = timers ? {...timers} : null;
      this.busy = true;
      this.writer.cancelPending();
      this.onState('saving', {hex});
      let result;
      try {
        await this.writer.whenIdle();
        result = await this.send(hex, requested);
        if (result.ok && (!result.persisted || !result.verified || result.hex !== hex))
          result = {ok:false, code:'save_unconfirmed'};
        if (result.ok && requested && (!result.timersVerified ||
            result.timers?.idleSeconds !== requested.idleSeconds || result.timers?.offSeconds !== requested.offSeconds))
          result = {ok:false, code:'timers_not_active'};
      } catch { result = {ok:false, code:'save_unconfirmed'}; }
      this.busy = false;
      // A failed operation may have changed flash; don't keep a stale claim.
      this.savedHex = result.ok ? hex : null;
      this.savedTimers = result.ok && result.timersVerified && result.timers ? {...result.timers} : null;
      this.writer.lastApplied = result.ok ? hex : null;
      this.onState(result.ok ? 'saved' : 'error', {...result, hex});
      return result;
    }
  }
  if (typeof module !== 'undefined') module.exports = {KeyboardSaver};
  else root.KeyboardSaver = KeyboardSaver;
})(typeof window !== 'undefined' ? window : globalThis);
