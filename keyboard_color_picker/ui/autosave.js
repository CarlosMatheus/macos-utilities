(function(root) {
  // Current color/timer persistence path. See docs/ARCHITECTURE.md for the
  // state machine and docs/HARDWARE.md for the save result contract.
  const T = typeof module !== 'undefined' ? require('./timers.js') : root.LightingTimers;
  const valid = settings => !!settings && /^#[0-9A-F]{6}$/.test(settings.hex) &&
    (settings.timers === null || T.valid(settings.timers));
  const copy = settings => ({hex:settings.hex,timers:settings.timers ? {...settings.timers} : null});
  const key = settings => settings ? `${settings.hex}:${settings.timers?.idleSeconds ?? ''}:${settings.timers?.offSeconds ?? ''}` : '';
  const verified = (result, settings) => result?.ok === true && result.persisted === true && result.verified === true && result.hex === settings.hex &&
    (!settings.timers || (result.timersVerified === true && T.equal(result.timers, settings.timers)));

  /**
   * Persist immutable {hex, timers} snapshots; null timers means preserve them.
   * send(snapshot, isCurrent) returns a Promise of the native save result and
   * must check isCurrent() after queueing but before dispatching to hardware.
   * onState(phase, data) describes the latest draft; onSaved(snapshot, result)
   * records any confirmed hardware success, including an older in-flight edit.
   * delay and minInterval are milliseconds. Neither is a hardware timeout.
   * New edits replace queued work, never interrupt an already-dispatched save.
   */
  class AutoSaver {
    constructor(send, onState, onSaved = () => {}, delay = 600, minInterval = 2000) {
      Object.assign(this,{send,onState,onSaved,delay,minInterval,pending:null,saved:null,busy:false,
        held:false,timer:null,revision:0,lastStarted:-Infinity,phase:'ready',dirty:false,active:false});
    }
    seed(settings) {
      // A read establishes stored bytes, not activation. The first deliberate
      // selection must still reach the helper even if it matches this snapshot.
      if (!this.busy && !this.pending && !this.dirty && valid(settings)) {this.saved=copy(settings);this.active=false;}
    }
    emit(phase, data={}) { this.phase=phase;this.onState(phase,data); }
    schedule(settings, force=false) {
      if (!valid(settings)) { this.cancelPending();return false; }
      this.pending={settings:copy(settings),force,revision:++this.revision,due:Date.now()+this.delay};
      this.dirty=true;
      this.emit('waiting',{...copy(settings),inFlight:this.busy});
      this.arm();return true;
    }
    hold(held) {
      this.held=held;
      if (held) clearTimeout(this.timer);
      else if (this.pending) { this.pending.due=Date.now()+this.delay;this.arm(); }
    }
    cancelPending() {
      clearTimeout(this.timer);this.pending=null;this.revision++;
      // Invalid input can replace a valid pending draft. Keep dirty=true so
      // closing the app cannot silently discard that edit.
    }
    invalidate() { this.cancelPending();this.dirty=true;this.emit('invalid',{}); }
    arm() {
      clearTimeout(this.timer);
      if (!this.pending || this.busy || this.held) return;
      const due=Math.max(this.pending.due,this.lastStarted+this.minInterval);
      this.timer=setTimeout(()=>this.drain(),Math.max(0,due-Date.now()));
    }
    async drain() {
      if (this.busy || this.held || !this.pending) return;
      if (Date.now()<Math.max(this.pending.due,this.lastStarted+this.minInterval)) {this.arm();return;}
      const job=this.pending;this.pending=null;
      if (!job.force && this.active && key(job.settings)===key(this.saved)) {
        this.dirty=false;this.emit('saved',{...copy(job.settings),unchanged:true});return;
      }
      this.busy=true;this.lastStarted=Date.now();
      this.emit('saving',copy(job.settings));
      let result;
      try {
        result=await this.send(copy(job.settings),()=>job.revision===this.revision);
        if (result?.ok && !verified(result,job.settings)) result={ok:false,code:'save_unconfirmed'};
      } catch { result={ok:false,code:'helper'}; }
      if (!result) result={ok:false,code:'helper'};
      if(result.code!=='superseded') {
        this.saved=result.ok ? copy(job.settings) : null;
        this.active=!!result.ok;
      }
      this.busy=false;
      if (result.ok) this.onSaved(copy(job.settings),result);
      if (job.revision===this.revision) {
        this.dirty=!result.ok;
        this.emit(result.ok?'saved':'error',{...result,...copy(job.settings)});
      } else if (this.pending) this.emit('waiting',{...copy(this.pending.settings),inFlight:false});
      else this.emit('invalid',{});
      // A failed write may already have reached flash. Do not automatically
      // retry it; a fresh edit or an explicit Retry is required.
      this.arm();
    }
  }

  // Serialize reads, brightness commands, and profile saves in the UI too,
  // so nothing races the native flash-write guard or times out in a long queue.
  class HardwareQueue {
    constructor() {this.tail=Promise.resolve();}
    run(operation) {
      const result=this.tail.then(operation);
      // Return rejection to this caller without poisoning subsequent jobs.
      this.tail=result.catch(()=>{});
      return result;
    }
  }
  const api={AutoSaver,HardwareQueue,valid,verified,key};
  if (typeof module !== 'undefined') module.exports=api;
  else root.KeyboardAutoSave=api;
})(typeof window !== 'undefined'?window:globalThis);
