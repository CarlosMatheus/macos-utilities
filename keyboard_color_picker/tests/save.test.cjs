const {test} = require('node:test');
const assert = require('node:assert/strict');
const {execFileSync} = require('node:child_process');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const {DebouncedWriter} = require('../ui/scheduler.js');
// KeyboardSaver cases below cover the legacy manual-save controller, not the
// current app's auto-saving policy. See autosave.test.cjs for that behavior.
const {KeyboardSaver} = require('../ui/save.js');
const T = require('../ui/timers.js');
const delay = ms => new Promise(resolve => setTimeout(resolve, ms));

test('native save preserves unrelated settings and handles failures without unsafe retries', () => {
  const folder = fs.mkdtempSync(path.join(os.tmpdir(), 'keyboard-profile-tests-'));
  try {
    const binary = path.join(folder, 'profiles-test');
    execFileSync('/usr/bin/clang', ['-Wall', '-Wextra', '-Wno-unused-function', '-fsanitize=address,undefined',
      path.join(__dirname, 'native-profiles.c'), '-o', binary]);
    const {profile} = require('./factory-profile.json');
    const output = execFileSync(binary, [profile, folder], {encoding:'utf8'});
    assert.match(output, /Native profile safety tests passed/);
    const backup = JSON.parse(fs.readFileSync(path.join(folder, 'backup-1.json')));
    assert.equal(backup.source, profile);
    assert.equal(backup.profile, 'ff'.repeat(255));
    assert.equal(backup.directory, 'ff'.repeat(255));
    assert.equal(fs.statSync(path.join(folder, 'backup-1.json')).mode & 0o777, 0o600);
  } finally { fs.rmSync(folder, {recursive:true, force:true}); }
});

test('save cancels pending preview, waits for active preview and blocks double clicks', async () => {
  const events = []; let resolvePreview, resolveSave;
  const writer = new DebouncedWriter(hex => { events.push(['preview',hex]); return new Promise(r => resolvePreview = r); }, () => {}, () => {}, 5);
  const saver = new KeyboardSaver(writer, hex => { events.push(['save',hex]); return new Promise(r => resolveSave = r); }, () => {});
  writer.schedule('#FF0000'); await delay(15);
  writer.schedule('#0000FF');
  const saving = saver.save('#FFFFFF');
  assert.equal(saver.busy, true);
  assert.equal((await saver.save('#000000')).code, 'busy');
  await delay(15); assert.deepEqual(events, [['preview','#FF0000']]);
  resolvePreview({ok:true}); await delay(5);
  assert.deepEqual(events, [['preview','#FF0000'],['save','#FFFFFF']]);
  resolveSave({ok:true, persisted:true, verified:true, hex:'#FFFFFF'});
  await saving;
  assert.equal(saver.savedHex, '#FFFFFF'); assert.equal(writer.lastApplied, '#FFFFFF');
  assert.equal(saver.busy, false);
});

test('save reports success only with matching color AND verified onboard persistence', async () => {
  for (const result of [{ok:true}, {ok:true,persisted:true}, {ok:true,persisted:true,verified:true,hex:'#000000'}, {ok:false,code:'backup'}]) {
    const states = [];
    const writer = new DebouncedWriter(() => {}, () => {});
    const saver = new KeyboardSaver(writer, async () => result, kind => states.push(kind));
    saver.savedHex = '#FFFFFF';
    assert.equal((await saver.save('#FFFFFF')).ok, false);
    assert.deepEqual(states, ['saving','error']);
    assert.equal(saver.savedHex, null); assert.equal(writer.lastApplied, null);
  }
});

test('exploring colors never writes onboard memory', async () => {
  let saves = 0;
  const writer = new DebouncedWriter(async () => ({ok:true}), () => {}, () => {}, 5);
  new KeyboardSaver(writer, async () => { saves++; }, () => {});
  writer.schedule('#123456'); writer.schedule('#D4C2C1'); await delay(15);
  assert.equal(saves, 0);
});

test('timer validation, units and comparison handle boundaries without coercion', () => {
  for (const timers of [{idleSeconds:15,offSeconds:15},{idleSeconds:60,offSeconds:600},{idleSeconds:3600,offSeconds:3600}]) assert(T.valid(timers));
  for (const timers of [null,{}, {idleSeconds:0,offSeconds:300},{idleSeconds:600,offSeconds:60},
    {idleSeconds:15,offSeconds:3601},{idleSeconds:'60',offSeconds:300},{idleSeconds:15.5,offSeconds:300}]) assert(!T.valid(timers));
  assert(T.equal({idleSeconds:60,offSeconds:600},{idleSeconds:60,offSeconds:600}));
  assert(!T.equal(null,null));
  assert(!T.equal({idleSeconds:60,offSeconds:600},{idleSeconds:60,offSeconds:300}));
  assert.equal(T.label(15), '15 seconds'); assert.equal(T.label(60), '1 minute'); assert.equal(T.label(600), '10 minutes');
});

test('saving captures timer selections and requires both saved and active timer confirmation', async () => {
  const writer = new DebouncedWriter(async () => ({ok:true}), () => {});
  let sent;
  const saver = new KeyboardSaver(writer, async (hex,timers) => {
    sent = {...timers}; return {ok:true,hex,persisted:true,verified:true,timersVerified:true,timers};
  }, () => {});
  const selected = {idleSeconds:60,offSeconds:600};
  const saving = saver.save('#F7D3D3',selected);
  selected.offSeconds = 900;
  assert((await saving).ok);
  assert.deepEqual(sent,{idleSeconds:60,offSeconds:600});
  assert.deepEqual(saver.savedTimers,sent);
  for (const result of [
    {timers:{idleSeconds:60,offSeconds:600}},
    {timersVerified:true,timers:{idleSeconds:60,offSeconds:300}},
    {timersVerified:true}
  ]) {
    saver.send = async hex => ({ok:true,hex,persisted:true,verified:true,...result});
    assert.equal((await saver.save('#F7D3D3',sent)).code,'timers_not_active');
    assert.equal(saver.savedTimers,null);
  }
});
