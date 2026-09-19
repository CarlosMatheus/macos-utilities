(() => {
  const $=id=>document.getElementById(id), C=ColorMath, T=LightingTimers, B=KeyboardBrightness, A=KeyboardAutoSave;
  const hasNative=!!window.webkit?.messageHandlers?.keyboard;
  const requests=new Map(), hardware=new A.HardwareQueue();
  let requestID=0;
  window.receiveNative=({id,result})=>{
    const pending=requests.get(id);
    if(pending){clearTimeout(pending.timeout);requests.delete(id);pending.resolve(result);}
  };
  function request(action,extra={}) {
    if(!hasNative)return Promise.resolve({ok:false,code:'preview'});
    return new Promise(resolve=>{
      const id=++requestID;
      const timeout=action==='save'?null:setTimeout(()=>{requests.delete(id);resolve({ok:false,code:'helper'});},18000);
      requests.set(id,{resolve,timeout});
      window.webkit.messageHandlers.keyboard.postMessage({id,action,...extra});
    });
  }
  const native=(action,extra={})=>action==='copy'?request(action,extra):hardware.run(()=>request(action,extra));
  const errors={
    asleep:['Wake your keyboard','Press a key on the PRO X TKL, then click Retry.'],
    disconnected:['Keyboard not found','Connect its LIGHTSPEED receiver, then click Retry.'],
    access:['Receiver access unavailable','Close any app using the receiver exclusively, then retry.'],
    unsupported:['Lighting control unavailable','This keyboard did not report supported lighting controls.'],
    ambiguous:['More than one PRO X TKL found','Connect just the keyboard you want to change, then retry.'],
    helper:['Couldn’t reach the keyboard','Check the receiver and wake the keyboard, then retry.'],
    preview:['Preview mode','Open Keyboard Color.app to apply and save changes to your keyboard.'],
    invalid:['Check your color','Use a six-digit HEX color or whole RGB values from 0 to 255.'],
    busy:['Keyboard is busy','Wait for the other operation to finish, then retry.'],
    profile_unsupported:['Save unavailable','The keyboard did not report the supported onboard profile format. Wake it and retry.'],
    profile_invalid:['Profile needs attention','The existing profile could not be validated. Nothing was overwritten.'],
    profile_read:['Couldn’t read onboard memory','Wake the keyboard and click Retry.'],
    profile_animation:['Custom animation detected','Saving was stopped to avoid overwriting your custom animation.'],
    profile_changed:['Profile changed during saving','Another app changed the profile. Close it and retry.'],
    backup:['Couldn’t back up the profile','No keyboard memory was changed. Check available disk space and folder access.'],
    save_unconfirmed:['Save could not be verified','Check the connection before retrying; the write may have completed.'],
    saved_not_active:['Saved, but activation failed','The profile was verified in memory. Wake the keyboard and click Retry.'],
    invalid_timers:['Check your timings','Lights off cannot be earlier than idle lighting.'],
    timers_unavailable:['Couldn’t read active timers','No settings were saved. Wake the keyboard and retry.'],
    timers_not_active:['Timer activation wasn’t verified','The write may have completed. Read from keyboard before retrying.'],
    brightness_unsupported:['Brightness unavailable','The keyboard did not report the supported brightness controls.'],
    brightness_unavailable:['Couldn’t read brightness','Wake the keyboard and click Read from keyboard above.'],
    brightness_unconfirmed:['Brightness not confirmed','Read from keyboard to check the actual level, or move the slider to retry.'],
    invalid_brightness:['Check your brightness','Choose Off, 12%, 25%, 50% or 100%.']
  };
  let saved='#FFFFFF';
  try{saved=localStorage.getItem('lastAppliedColor')||saved;}catch{}
  let state=C.rgbToHSV(C.fromHex(saved)||[255,255,255]), selectedHex=C.toHex(C.hsvToRGB(state.h,state.s,state.v));
  let edited=false,timerDraft=null,timerLoading=false,deferredEdit=false;
  const gestures=new Set();
  for(const id of ['idle-timeout','off-timeout']) {
    for(const seconds of T.choices)$(id).add(new Option(T.label(seconds),String(seconds)));
    $(id).value='300';
  }
  function showTimers(timers) {
    for(const [id,value] of [['idle-timeout',timers.idleSeconds],['off-timeout',timers.offSeconds]]) {
      if(![...$(id).options].some(o=>Number(o.value)===value))$(id).add(new Option(T.label(value),String(value)));
      $(id).value=String(value);
    }
  }
  function connection(label,mode){$('connection-label').textContent=label;$('connection').dataset.state=mode;}
  function status(kind,data={}) {
    document.querySelector('.apply-status').dataset.state=kind;
    $('retry').hidden=kind!=='error'||['preview','invalid','invalid_timers'].includes(data.code);
    $('auto-badge').hidden=kind==='error';
    if(kind==='waiting') {
      $('status-title').textContent='Waiting for your final choice…';
      $('status-detail').textContent=data.inFlight?'Finishing the previous save; your latest edit is queued.':'Pause and release the slider to apply and save automatically.';
      $('status-icon').textContent='·';
    } else if(kind==='saving') {
      $('status-title').textContent='Applying & saving '+data.hex;
      $('status-detail').textContent='Keep the keyboard connected. You can keep adjusting your next choice.';
      $('status-icon').textContent='↗';
    } else if(kind==='saved') {
      $('status-title').textContent=data.hex+' saved to your keyboard';
      $('status-detail').textContent=data.unchanged?'Already stored · No new memory write needed.':'Applied and read-back verified · App can be closed.';
      $('status-icon').textContent='✓';connection('Connected','ready');
    } else if(kind==='error') {
      const [title,detail]=errors[data.code]||errors.helper;
      $('status-title').textContent=title;$('status-detail').textContent=detail;$('status-icon').textContent='!';
      connection(data.code==='preview'?'Preview':'Needs attention','error');
    } else if(kind==='ready') {
      $('status-title').textContent='Ready · Changes save automatically';
      $('status-detail').textContent='Color, color brightness and timings are saved after you settle.';
      $('status-icon').textContent='✓';connection('Connected','ready');
    }
  }
  const autosaver=new A.AutoSaver((settings,isCurrent)=>hardware.run(()=>isCurrent()?request('save',settings.timers?settings:{hex:settings.hex}):{ok:false,code:'superseded'}), (kind,data)=>{
    if(kind!=='invalid')status(kind,data);
    if(data.backup)document.querySelector('.apply-status').title='Profile backup: '+data.backup;
    refreshControls();
  }, settings=>{
    try{localStorage.setItem('lastAppliedColor',settings.hex);}catch{}
    if(!brightness.busy)brightness.load();
  });
  const brightness=new B.BrightnessControl(()=>native('getBrightness'),value=>native('brightness',{value}),()=>refreshControls());

  function refreshControls() {
    document.body.dataset.saving=String(autosaver.busy);
    $('timing-fields').disabled=!timerDraft||timerLoading;
    $('reload-timers').disabled=!hasNative||autosaver.busy||!!autosaver.pending||timerLoading;
    $('timing-panel').dataset.invalid=String(!!timerDraft&&!T.valid(timerDraft));
    if(timerLoading)$('timing-status').textContent='Reading saved timers…';
    else if(!hasNative)$('timing-status').textContent='Open the native app to read and change keyboard timings.';
    else if(!timerDraft)$('timing-status').textContent='Wake the keyboard, then click Read from keyboard.';
    else if(!T.valid(timerDraft))$('timing-status').textContent='Lights off must be at the same time as, or later than, idle lighting.';
    else if(!T.equal(timerDraft,autosaver.saved?.timers)&&autosaver.dirty)$('timing-status').textContent='Timing changes will be saved with your latest color.';
    else $('timing-status').textContent='Read from keyboard memory · Idle uses your saved solid color.';
    const known=B.valid(brightness.value);
    $('brightness').disabled=!hasNative||autosaver.busy||!known||brightness.phase==='reading';
    $('reload-brightness').disabled=!hasNative||autosaver.busy||brightness.busy;
    $('brightness-panel').dataset.state=brightness.phase;
    $('brightness-value').textContent=known?B.label(brightness.value):'—';
    if(known)$('brightness').value=B.levels.indexOf(brightness.value);
    $('brightness').setAttribute('aria-valuetext',known?B.label(brightness.value):'Unknown');
    let text;
    if(!hasNative)text='Open the native app to control keyboard brightness.';
    else if(brightness.phase==='reading')text='Reading keyboard brightness…';
    else if(brightness.phase==='waiting')text='Pause for a moment to apply '+B.label(brightness.value)+'.';
    else if(brightness.phase==='applying')text='Applying '+B.label(brightness.value)+'…';
    else if(brightness.phase==='error') {
      const [title,detail]=errors[brightness.error]||errors.brightness_unavailable;
      text=title+'. '+detail.replace('click Retry','click Read from keyboard above');
    } else text=brightness.value===0?'Hardware LEDs are off · Raise this level to see your color.':
      B.label(brightness.value)+(brightness.phase==='applied'?' applied · Read-back verified.':' read from keyboard · Independent of color brightness.');
    $('brightness-status').textContent=text;
    window.autoSaveState={phase:autosaver.phase,dirty:autosaver.dirty,busy:autosaver.busy,pending:!!autosaver.pending};
    if(hasNative)window.webkit.messageHandlers.keyboard.postMessage({id:++requestID,action:'activity',pending:autosaver.dirty||autosaver.busy||brightness.busy});
  }
  function queueDraft(force=false) {
    const invalidColor=!!document.querySelector('[aria-invalid="true"]');
    if(invalidColor||(timerDraft&&!T.valid(timerDraft))) {
      autosaver.invalidate();status('error',{code:invalidColor?'invalid':'invalid_timers'});return;
    }
    if(timerLoading){deferredEdit=true;autosaver.invalidate();status('waiting');return;}
    deferredEdit=false;autosaver.schedule({hex:selectedHex,timers:timerDraft},force);
  }
  $('brightness').addEventListener('input',()=>{if(!autosaver.busy)brightness.select(B.levels[Number($('brightness').value)]);});
  $('reload-brightness').addEventListener('click',()=>{if(!autosaver.busy)brightness.load();});
  for(const id of ['idle-timeout','off-timeout'])$(id).addEventListener('change',()=>{
    if(timerLoading||!timerDraft)return;
    timerDraft={idleSeconds:Number($('idle-timeout').value),offSeconds:Number($('off-timeout').value)};
    queueDraft();refreshControls();
  });
  async function readKeyboard() {
    if(autosaver.busy||autosaver.pending||timerLoading)return;
    timerLoading=true;refreshControls();
    const result=await native('probe');
    timerLoading=false;window.keyboardReady=true;
    if(T.valid(result.timers)){timerDraft={...result.timers};showTimers(timerDraft);}
    if(!edited&&C.fromHex(result.savedHex||'')){state=C.rgbToHSV(C.fromHex(result.savedHex));render();}
    if(result.ok&&C.fromHex(result.savedHex||''))autosaver.seed({hex:result.savedHex,timers:T.valid(result.timers)?result.timers:null});
    if(deferredEdit)queueDraft();
    else if(!autosaver.dirty)status(result.ok?'ready':'error',result);
    refreshControls();
    if(!result.ok||!T.valid(result.timers))$('timing-status').textContent='Timings could not be read. Wake the keyboard and try Read from keyboard again.';
  }
  $('reload-timers').addEventListener('click',readKeyboard);

  function render() {
    const rgb = C.hsvToRGB(state.h, state.s, state.v);
    selectedHex = C.toHex(rgb);
    $('preview').style.background = selectedHex;
    $('preview').style.color = (rgb[0]*.299 + rgb[1]*.587 + rgb[2]*.114) > 155 ? '#26272b' : '#fff';
    $('preview-hex').textContent = selectedHex;
    $('sv').style.backgroundColor = C.toHex(C.hsvToRGB(state.h, 1, 1));
    // Keep the selection ring inside the panel at its four extremes.
    $('sv-marker').style.left = `clamp(10px, ${state.s*100}%, calc(100% - 10px))`;
    $('sv-marker').style.top = `clamp(10px, ${(1-state.v)*100}%, calc(100% - 10px))`;
    $('sv-description').textContent = `Saturation ${Math.round(state.s*100)} percent, brightness ${Math.round(state.v*100)} percent`;
    $('hue').value = Math.round(state.h) % 360;
    $('hue').setAttribute('aria-valuetext', `${Math.round(state.h)%360} degrees`);
    $('hue-thumb').style.left = `${state.h / 359 * 100}%`;
    $('hue-thumb').style.background = C.toHex(C.hsvToRGB(state.h, 1, 1));
    $('hue-value').textContent = `${Math.round(state.h)%360}°`;
    $('color-brightness').value = (state.v * 100).toFixed(1);
    $('color-brightness').setAttribute('aria-valuetext', Math.round(state.v * 100) + ' percent');
    $('color-brightness-value').textContent = Math.round(state.v * 100) + '%';
    $('color-brightness').style.setProperty('--bright-color', C.toHex(C.hsvToRGB(state.h, state.s, 1)));
    if (document.activeElement !== $('hex')) $('hex').value = selectedHex;
    ['red','green','blue'].forEach((id,i) => { if (document.activeElement !== $(id)) $(id).value = rgb[i]; });
    $('hsv-output').textContent = `${Math.round(state.h)%360}°, ${Math.round(state.s*100)}%, ${Math.round(state.v*100)}%`;
    const [h,s,l] = C.hsl(state);
    $('hsl-output').textContent = `${h}°, ${s}%, ${l}%`;
    $('cmyk-output').textContent = C.cmyk(rgb).map(n => n+'%').join(', ');
    document.querySelectorAll('.swatch').forEach(button => button.setAttribute('aria-pressed', String(button.dataset.hex === selectedHex)));
  }
  function clearValidation() {
    $('validation').textContent = '';
    ['hex','red','green','blue'].forEach(id => $(id).removeAttribute('aria-invalid'));
  }
  function changed() { edited = true; clearValidation(); render(); queueDraft(); }
  function selectRGB(rgb) { state = C.rgbToHSV(rgb, state.h); changed(); }

  function moveSV(event) {
    const rect = $('sv').getBoundingClientRect();
    state.s = C.clamp((event.clientX - rect.left) / rect.width);
    state.v = 1 - C.clamp((event.clientY - rect.top) / rect.height);
    changed();
  }
  // Hold flash writes throughout a pointer/keyboard gesture, including pauses.
  for (const id of ['sv','hue','color-brightness']) {
    const el=$(id), start=()=>{gestures.add(id);autosaver.hold(true);}, end=()=>{gestures.delete(id);autosaver.hold(gestures.size>0);};
    el.addEventListener('pointerdown',event=>{if(event.button===0)start();});
    for(const event of ['pointerup','pointercancel','lostpointercapture'])el.addEventListener(event,end);
    el.addEventListener('keydown',event=>{if(['ArrowLeft','ArrowRight','ArrowUp','ArrowDown','Home','End','PageUp','PageDown'].includes(event.key))start();});
    el.addEventListener('keyup',end);el.addEventListener('blur',end);
  }
  window.addEventListener('pointerup',()=>{gestures.clear();autosaver.hold(false);});
  window.addEventListener('blur',()=>{dragging=false;gestures.clear();autosaver.hold(false);});
  $('color-brightness').addEventListener('input',event=>{state.v=C.clamp(Number(event.target.value)/100);changed();});
  let dragging = false;
  $('sv').addEventListener('pointerdown', event => {
    if (event.button !== 0) return;
    event.preventDefault(); $('sv').focus(); dragging = true;
    $('sv').setPointerCapture(event.pointerId); moveSV(event);
  });
  $('sv').addEventListener('pointermove', event => { if (dragging) moveSV(event); });
  $('sv').addEventListener('pointerup', () => { dragging = false; });
  $('sv').addEventListener('pointercancel', () => { dragging = false; });
  $('sv').addEventListener('lostpointercapture', () => { dragging = false; });
  $('sv').addEventListener('keydown', event => {
    const step = event.shiftKey ? .1 : .01;
    if (event.key === 'ArrowLeft') state.s = C.clamp(state.s-step);
    else if (event.key === 'ArrowRight') state.s = C.clamp(state.s+step);
    else if (event.key === 'ArrowUp') state.v = C.clamp(state.v+step);
    else if (event.key === 'ArrowDown') state.v = C.clamp(state.v-step);
    else return;
    event.preventDefault(); changed();
  });
  $('hue').addEventListener('input', event => { state.h = Number(event.target.value); changed(); });
  $('hex').addEventListener('input', event => {
    const raw = event.target.value.trim().replace(/^#/, '');
    const rgb = /^[\da-f]{6}$/i.test(raw) ? C.fromHex(raw) : null;
    if (rgb) selectRGB(rgb);
    else {
      edited = true; autosaver.invalidate(); event.target.setAttribute('aria-invalid', 'true');
      $('validation').textContent = 'Enter a six-digit HEX color, such as #D4C2C1.';
      status('error', {code:'invalid'});
      refreshControls();
    }
  });
  $('hex').addEventListener('change', event => {
    const rgb = C.fromHex(event.target.value);
    if (rgb) { selectRGB(rgb); event.target.value = selectedHex; }
  });
  $('hex').addEventListener('keydown', event => { if (event.key === 'Enter') event.target.blur(); });
  ['red','green','blue'].forEach(id => {
    $(id).addEventListener('input', () => {
      const inputs = ['red','green','blue'].map($);
      const valid = inputs.every(input => /^\d{1,3}$/.test(input.value) && Number(input.value) <= 255);
      if (valid) selectRGB(inputs.map(input => Number(input.value)));
      else { edited = true; autosaver.invalidate(); $(id).setAttribute('aria-invalid', 'true'); $('validation').textContent = 'RGB values must be whole numbers from 0 to 255.'; status('error', {code:'invalid'}); refreshControls(); }
    });
    $(id).addEventListener('keydown', event => { if (event.key === 'Enter') event.target.blur(); });
  });
  const colors = [['White','#FFFFFF'],['Warm white','#FFE5C1'],['Rose','#D4C2C1'],['Coral','#FF826B'],['Amber','#FFBE55'],['Mint','#94E5BD'],['Sky','#89CFFF'],['Lilac','#C2ACFF'],['Lights off','#000000']];
  colors.forEach(([name,hex]) => {
    const button = document.createElement('button');
    button.className = 'swatch'; button.style.setProperty('--swatch', hex); button.dataset.hex = hex;
    button.title = name; button.setAttribute('aria-label', name); button.setAttribute('aria-pressed', 'false');
    button.addEventListener('click', () => selectRGB(C.fromHex(hex)));
    $('swatches').append(button);
  });
  $('retry').addEventListener('click', () => queueDraft(true));
  $('copy').addEventListener('click', async () => {
    let ok = false;
    if (hasNative) ok = (await native('copy', { hex: selectedHex })).ok;
    else { try { await navigator.clipboard.writeText(selectedHex); ok = true; } catch {} }
    $('copy').title = ok ? 'Copied ' + selectedHex : 'Select the HEX field to copy';
    $('validation').textContent = ok ? 'Copied ' + selectedHex : 'Select the HEX field and press ⌘C to copy.';
    setTimeout(() => { if (!$('hex').hasAttribute('aria-invalid')) $('validation').textContent = ''; }, 1600);
  });
  render();
  readKeyboard();
  brightness.load();
})();
