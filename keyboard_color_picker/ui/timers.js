(function(root) {
  const choices = [15,30,60,120,300,600,900,1800,3600];
  function valid(timers) {
    return !!timers && Number.isInteger(timers.idleSeconds) && Number.isInteger(timers.offSeconds) &&
      timers.idleSeconds >= 15 && timers.idleSeconds <= 3600 &&
      timers.offSeconds >= timers.idleSeconds && timers.offSeconds <= 3600;
  }
  function equal(a, b) {
    return !!a && !!b && a.idleSeconds === b.idleSeconds && a.offSeconds === b.offSeconds;
  }
  function label(seconds) {
    if (seconds % 60) return seconds + ' seconds';
    const minutes = seconds / 60;
    return minutes + (minutes === 1 ? ' minute' : ' minutes');
  }
  const api = {choices, valid, equal, label};
  if (typeof module !== 'undefined') module.exports = api;
  else root.LightingTimers = api;
})(typeof window !== 'undefined' ? window : globalThis);
