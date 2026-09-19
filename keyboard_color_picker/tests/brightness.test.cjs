const {test} = require('node:test');
const assert = require('node:assert/strict');
const {execFileSync} = require('node:child_process');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const B = require('../ui/brightness.js');
const delay = ms => new Promise(resolve => setTimeout(resolve,ms));
const response = value => ({ok:true,brightnessVerified:true,brightness:{value,min:0,max:100,steps:5}});

test('native brightness validates capabilities, limits writes and verifies readback', () => {
  const folder = fs.mkdtempSync(path.join(os.tmpdir(),'keyboard-brightness-tests-'));
  try {
    const binary = path.join(folder,'brightness-test');
    execFileSync('/usr/bin/clang',['-Wall','-Wextra','-fsanitize=address,undefined',path.join(__dirname,'native-brightness.c'),'-o',binary]);
    assert.match(execFileSync(binary,{encoding:'utf8'}),/Native brightness safety tests passed/);
  } finally { fs.rmSync(folder,{recursive:true,force:true}); }
});

test('brightness offers only verified levels and requires validated device readback', () => {
  assert.deepEqual(B.levels,[0,12,25,50,100]);
  for(const value of B.levels)assert(B.valid(value));
  for(const value of [null,undefined,'50',true,-1,37,101,12.5])assert(!B.valid(value));
  assert.equal(B.label(0),'Off'); assert.equal(B.label(12),'12%');
  assert(B.validResult(response(50)));
  for(const result of [null,{}, {ok:true}, {...response(50),brightnessVerified:false},response(37)])assert(!B.validResult(result));
});

test('loading and re-reading brightness never writes or caches an assumed level', async () => {
  let writes=0, hardware=100;
  const control = new B.BrightnessControl(async()=>response(hardware),async()=>{writes++;},()=>{},5);
  assert(!control.select(50));
  await control.load();assert.equal(control.value,100);assert.equal(control.phase,'ready');
  hardware=12;await control.load();assert.equal(control.value,12);assert.equal(writes,0);
  control.read=async()=>({ok:false,code:'asleep'});
  await control.load();assert.equal(control.value,null);assert.equal(control.confirmed,null);assert.equal(control.error,'asleep');
  assert(!control.select(50));
  control.read=async()=>response(25);await control.load();assert.equal(control.value,25);
});

test('brightness debounces, sends only the last step and permits off', async () => {
  const sent=[];
  const control=new B.BrightnessControl(async()=>response(100),async value=>{sent.push(value);return response(value);},()=>{},10);
  await control.load();
  control.select(12);control.select(25);control.select(50);
  assert.equal(control.busy,true);assert.equal(control.confirmed,100);
  await delay(25);assert.deepEqual(sent,[50]);assert.equal(control.confirmed,50);assert.equal(control.busy,false);
  control.select(0);await delay(25);assert.equal(control.confirmed,0);
  control.select(0);await delay(25);assert.deepEqual(sent,[50,0,0]); // physical brightness button may have changed it
});

test('slow brightness writes cannot overwrite newer selections; reads wait until settled', async () => {
  let finish;const sent=[];
  const control=new B.BrightnessControl(async()=>response(100),value=>{sent.push(value);return new Promise(r=>finish=r);},()=>{},5);
  await control.load();control.select(50);await delay(15);
  control.select(25);control.select(12);await delay(15);
  await control.load();assert.equal(control.value,12);assert.deepEqual(sent,[50]);
  finish(response(50));await delay(10);assert.equal(control.value,12);assert.deepEqual(sent,[50,12]);
  finish(response(12));await delay(10);assert.equal(control.confirmed,12);assert.equal(control.busy,false);
});

test('failed or mismatched brightness writes never claim success and can be retried', async () => {
  for(const result of [{ok:false,code:'asleep'},response(25),{ok:true},null]) {
    const control=new B.BrightnessControl(async()=>response(100),async()=>result,()=>{},5);
    await control.load();control.select(50);await delay(15);
    assert.equal(control.phase,'error');assert.equal(control.confirmed,null);assert.equal(control.busy,false);
    control.write=async value=>response(value);control.select(50);await delay(15);
    assert.equal(control.confirmed,50);assert.equal(control.phase,'applied');
  }
});
