(function (root) {
  // Generic single-value writer used by Hardware LED level. The `hex` field
  // name is historical: that caller passes a numeric level, not an RGB string.
  // Profile auto-saving uses AutoSaver instead (see docs/ARCHITECTURE.md).
  class DebouncedWriter {
    constructor(send, onState, onApplied = () => {}, delay = 350) {
      Object.assign(this, { send, onState, onApplied, delay, busy: false, ready: false,
                            pending: null, revision: 0, timer: null, lastApplied: null, idleWaiters: [] });
    }
    schedule(hex, force = false) {
      clearTimeout(this.timer);
      this.pending = { hex, force, revision: ++this.revision };
      this.ready = false;
      this.onState('waiting', { hex });
      this.timer = setTimeout(() => { this.ready = true; this.drain(); }, this.delay);
    }
    cancelPending() {
      clearTimeout(this.timer);
      this.pending = null;
      this.ready = false;
      this.revision++;
    }
    whenIdle() {
      return this.busy ? new Promise(resolve => this.idleWaiters.push(resolve)) : Promise.resolve();
    }
    async drain() {
      if (this.busy || !this.ready || !this.pending) return;
      const job = this.pending;
      this.pending = null;
      this.ready = false;
      if (job.hex === this.lastApplied && !job.force) {
        this.onState('applied', { hex: job.hex });
        return;
      }
      this.busy = true;
      this.onState('applying', { hex: job.hex });
      let result;
      try { result = await this.send(job.hex); }
      catch { result = { ok: false, code: 'helper' }; }
      if (result.ok) {
        this.lastApplied = job.hex;
        this.onApplied(job.hex);
      }
      this.busy = false;
      this.idleWaiters.splice(0).forEach(resolve => resolve());
      if (job.revision === this.revision)
        this.onState(result.ok ? 'applied' : 'error', { ...result, hex: job.hex });
      this.drain();
    }
  }
  if (typeof module !== 'undefined') module.exports = { DebouncedWriter };
  else root.DebouncedWriter = DebouncedWriter;
})(typeof window !== 'undefined' ? window : globalThis);
