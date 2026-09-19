(function (root) {
  const clamp = (n, min = 0, max = 1) => Math.min(max, Math.max(min, n));
  function hsvToRGB(h, s, v) {
    const hue = ((h % 360) + 360) % 360 / 60;
    const c = v * s, x = c * (1 - Math.abs(hue % 2 - 1)), m = v - c;
    const sectors = [[c, x, 0], [x, c, 0], [0, c, x], [0, x, c], [x, 0, c], [c, 0, x]];
    return sectors[Math.floor(hue)].map(n => Math.round(clamp(n + m) * 255));
  }
  function rgbToHSV([r, g, b], fallbackHue = 0) {
    [r, g, b] = [r, g, b].map(n => n / 255);
    const hi = Math.max(r, g, b), lo = Math.min(r, g, b), d = hi - lo;
    let h = fallbackHue;
    if (d) {
      h = hi === r ? ((g - b) / d) % 6 : hi === g ? (b - r) / d + 2 : (r - g) / d + 4;
      h = (h * 60 + 360) % 360;
    }
    return { h, s: hi ? d / hi : 0, v: hi };
  }
  const toHex = rgb => '#' + rgb.map(n => clamp(Math.round(n), 0, 255).toString(16).padStart(2, '0')).join('').toUpperCase();
  function fromHex(text) {
    let hex = text.trim().replace(/^#/, '');
    if (/^[\da-f]{3}$/i.test(hex)) hex = [...hex].map(c => c + c).join('');
    if (!/^[\da-f]{6}$/i.test(hex)) return null;
    return [0, 2, 4].map(i => parseInt(hex.slice(i, i + 2), 16));
  }
  function hsl({ h, s, v }) {
    const l = v * (1 - s / 2);
    return [Math.round(h) % 360, Math.round((l === 0 || l === 1 ? 0 : (v - l) / Math.min(l, 1 - l)) * 100), Math.round(l * 100)];
  }
  function cmyk(rgb) {
    const [r, g, b] = rgb.map(n => n / 255), k = 1 - Math.max(r, g, b);
    if (k === 1) return [0, 0, 0, 100];
    return [(1-r-k)/(1-k), (1-g-k)/(1-k), (1-b-k)/(1-k), k].map(n => Math.round(n * 100));
  }
  const api = { clamp, hsvToRGB, rgbToHSV, toHex, fromHex, hsl, cmyk };
  if (typeof module !== 'undefined') module.exports = api;
  else root.ColorMath = api;
})(typeof window !== 'undefined' ? window : globalThis);
