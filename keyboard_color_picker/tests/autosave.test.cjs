const {test}=require('node:test');
const assert=require('node:assert/strict');
const {AutoSaver,HardwareQueue}=require('../ui/autosave.js');
const C=require('../ui/color.js');
const wait=ms=>new Promise(r=>setTimeout(r,ms));
const settings=(hex='#FFD7D7',idleSeconds=120)=>({hex,timers:{idleSeconds,offSeconds:1800}});
const result=s=>({ok:true,hex:s.hex,persisted:true,verified:true,timers:s.timers,timersVerified:true});

test('automatic persistence debounces immutable color and timer snapshots',async()=>{
  const sent=[],states=[];
  const saver=new AutoSaver(async s=>{sent.push(s);return result(s);},(phase)=>states.push(phase),()=>{},10,0);
  const draft=settings();saver.schedule(settings('#FFFFFF'));saver.schedule(draft);
  draft.hex='#000000';draft.timers.idleSeconds=600;
  assert.equal(sent.length,0);await wait(30);
  assert.deepEqual(sent,[settings()]);assert.equal(states.at(-1),'saved');assert.equal(saver.dirty,false);
  saver.schedule(settings());await wait(30);assert.equal(sent.length,1);
});
test('reading initial settings never writes; first user choice still activates the profile',async()=>{
  let sends=0;const saver=new AutoSaver(async s=>{sends++;return result(s);},()=>{},()=>{},5,0);
  saver.seed(settings());await wait(15);assert.equal(sends,0);
  saver.schedule(settings());await wait(15);assert.equal(sends,1);
  saver.schedule(settings());await wait(15);assert.equal(sends,1);
});
test('dragging pauses all writes until release and a fresh debounce',async()=>{
  let sends=0;const saver=new AutoSaver(async s=>{sends++;return result(s);},()=>{},()=>{},10,0);
  saver.hold(true);saver.schedule(settings());await wait(35);assert.equal(sends,0);
  saver.hold(false);await wait(3);assert.equal(sends,0);await wait(25);assert.equal(sends,1);
});
test('latest edit wins during a slow save, without concurrent writes or stale success',async()=>{
  const sent=[],resolve=[],states=[];
  const saver=new AutoSaver(s=>{sent.push(s);return new Promise(r=>resolve.push(r));},(p,s)=>states.push([p,s.hex]),()=>{},5,0);
  saver.schedule(settings('#FFFFFF'));await wait(15);
  saver.schedule(settings('#000000'));saver.schedule(settings('#FF0000',600));await wait(15);
  assert.equal(sent.length,1);resolve.shift()(result(sent[0]));await wait(15);
  assert.equal(sent.length,2);assert.deepEqual(sent[1],settings('#FF0000',600));
  assert(!states.some(([p,h])=>p==='saved'&&h==='#FFFFFF'));
  resolve.shift()(result(sent[1]));await wait(5);assert.equal(saver.dirty,false);
});
test('minimum spacing limits profile writes even across separate short pauses',async()=>{
  const starts=[];const saver=new AutoSaver(async s=>{starts.push(Date.now());return result(s);},()=>{},()=>{},5,70);
  saver.schedule(settings());await wait(20);saver.schedule(settings('#FFFFFF'));await wait(20);
  assert.equal(starts.length,1);await wait(70);assert.equal(starts.length,2);assert(starts[1]-starts[0]>=69);
});
test('invalid input cancels pending saves and never lets an old response clear dirty state',async()=>{
  let finish,sends=0;const states=[];
  const saver=new AutoSaver(s=>{sends++;return new Promise(r=>finish=()=>r(result(s)));},p=>states.push(p),()=>{},5,0);
  saver.schedule(settings());saver.invalidate();await wait(15);assert.equal(sends,0);assert(saver.dirty);
  saver.schedule(settings());await wait(15);saver.invalidate();finish();await wait(5);
  assert(saver.dirty);assert.equal(states.at(-1),'invalid');
});
test('autosave requires persistence and exact timer readback; failures are not endlessly retried',async()=>{
  for(const bad of [{ok:false,code:'asleep'},{ok:true}, {...result(settings()),timersVerified:false}, {...result(settings()),hex:'#000000'}]) {
    let sends=0;const saver=new AutoSaver(async()=>{sends++;return bad;},()=>{},()=>{},5,0);
    saver.schedule(settings());await wait(20);assert.equal(saver.phase,'error');assert(saver.dirty);assert.equal(saver.saved,null);
    await wait(15);assert.equal(sends,1);
    saver.send=async s=>{sends++;return result(s);};saver.schedule(settings(),true);await wait(20);
    assert.equal(saver.phase,'saved');assert.equal(sends,2);
  }
});
test('hardware queue serializes brightness and saves, and superseded queued saves never reach hardware',async()=>{
  const queue=new HardwareQueue(),sent=[];let release;
  queue.run(()=>new Promise(r=>release=r));
  const saver=new AutoSaver((s,current)=>queue.run(()=>{if(!current())return {ok:false,code:'superseded'};sent.push(s);return result(s);}),()=>{},()=>{},5,0);
  saver.schedule(settings());await wait(15);saver.schedule(settings('#FFFFFF'));await wait(15);
  release();await wait(20);assert.deepEqual(sent,[settings('#FFFFFF')]);assert.equal(saver.phase,'saved');
  await assert.rejects(queue.run(()=>Promise.reject(new Error('test'))));
  assert.equal(await queue.run(()=>42),42);
});
test('color brightness moves only HSV value, supports 75%, and can recover from black',()=>{
  const state=C.rgbToHSV(C.fromHex('#FFD7D7')),h=state.h,s=state.s;
  state.v=.75;assert.equal(C.toHex(C.hsvToRGB(state.h,state.s,state.v)),'#BFA1A1');
  assert.equal(state.h,h);assert.equal(state.s,s);
  state.v=0;assert.equal(C.toHex(C.hsvToRGB(state.h,state.s,state.v)),'#000000');
  state.v=1;assert.equal(C.toHex(C.hsvToRGB(state.h,state.s,state.v)),'#FFD7D7');
});
test('color-only auto-saving preserves unknown timers and still verifies persistence',async()=>{
  const sent=[];
  const saver=new AutoSaver(async s=>{sent.push(s);return {ok:true,persisted:true,verified:true,hex:s.hex};},()=>{},()=>{},5,0);
  saver.schedule({hex:'#123456',timers:null});await wait(20);
  assert.equal(saver.phase,'saved');assert.deepEqual(sent,[{hex:'#123456',timers:null}]);
});
