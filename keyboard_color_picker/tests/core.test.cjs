const { test } = require('node:test');
const assert = require('node:assert/strict');
const C = require('../ui/color.js');
const { DebouncedWriter } = require('../ui/scheduler.js');
const tick = () => new Promise(resolve => setImmediate(resolve));
const delay = ms => new Promise(resolve => setTimeout(resolve, ms));

test('picker colors round-trip exactly, including the reference rose and grayscale', () => {
  for (const hex of ['#D4C2C1','#FFFFFF','#000000','#808080','#FF0000','#00FF00','#0000FF','#FFE5C1','#89CFFF']) {
    const rgb = C.fromHex(hex), hsv = C.rgbToHSV(rgb);
    assert.equal(C.toHex(C.hsvToRGB(hsv.h,hsv.s,hsv.v)), hex);
  }
  assert.deepEqual(C.cmyk([0,0,0]), [0,0,0,100]);
  assert.deepEqual(C.hsl(C.rgbToHSV([255,255,255])), [0,0,100]);
  assert.equal(C.rgbToHSV([255,255,255], 210).h, 210);
  assert.equal(C.toHex(C.fromHex(' #abc ')), '#AABBCC');
  for (const invalid of ['', '#abcxyz', '#FFFFFFFF', 'red', '#12345']) assert.equal(C.fromHex(invalid), null);
});

test('a burst waits for the pause and sends only its final color', async () => {
  const sent = [];
  const writer = new DebouncedWriter(async hex => { sent.push(hex); return {ok:true}; }, () => {}, () => {}, 20);
  for (const hex of ['#FF0000','#00FF00','#0000FF']) writer.schedule(hex);
  assert.deepEqual(sent, []);
  await delay(40);
  assert.deepEqual(sent, ['#0000FF']);
  writer.schedule('#0000FF');
  await delay(40);
  assert.equal(sent.length, 1, 'identical applied colors are deduplicated');
});

test('slow hardware never runs in parallel and superseded colors are dropped', async () => {
  const sent = [], states = [], resolvers = [];
  const writer = new DebouncedWriter(hex => { sent.push(hex); return new Promise(r => resolvers.push(r)); },
    (kind,data) => states.push([kind,data.hex]), () => {}, 5);
  writer.schedule('#FF0000'); await delay(15);
  writer.schedule('#00FF00'); await delay(15);
  writer.schedule('#FFFFFF'); await delay(15);
  assert.deepEqual(sent, ['#FF0000']);
  resolvers.shift()({ok:true}); await tick();
  assert.deepEqual(sent, ['#FF0000','#FFFFFF']);
  assert(!states.some(([kind,hex]) => kind === 'applied' && hex === '#FF0000'));
  resolvers.shift()({ok:true}); await tick();
  assert.deepEqual(states.at(-1), ['applied','#FFFFFF']);
});

test('the newest color still waits for its own pause after an earlier command completes', async () => {
  const sent = [], resolvers = [];
  const writer = new DebouncedWriter(hex => { sent.push(hex); return new Promise(r => resolvers.push(r)); }, () => {}, () => {}, 30);
  writer.schedule('#FF0000'); await delay(45);
  writer.schedule('#FFFFFF');
  resolvers.shift()({ok:true}); await tick();
  assert.deepEqual(sent, ['#FF0000']);
  await delay(45);
  assert.deepEqual(sent, ['#FF0000','#FFFFFF']);
  resolvers.shift()({ok:true}); await tick();
});

test('errors are visible, retry works, and invalid input cancels queued writes', async () => {
  let calls = 0;
  const states = [];
  const writer = new DebouncedWriter(async () => ({ok:++calls > 1, code:'asleep'}),
    kind => states.push(kind), () => {}, 5);
  writer.schedule('#FFFFFF'); await delay(15);
  assert.equal(states.at(-1), 'error');
  writer.schedule('#FFFFFF', true); await delay(15);
  assert.equal(states.at(-1), 'applied');
  writer.schedule('#000000'); writer.cancelPending(); await delay(15);
  assert.equal(calls, 2);
});
