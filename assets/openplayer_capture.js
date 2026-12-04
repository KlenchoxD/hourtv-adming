(() => {
  // Observe the normal player's media requests. No config/token decryption or
  // private play endpoint is implemented here.
  if (location.hostname !== 'openplayer.sbs' || window.__hourtvCapture) return;
  window.__hourtvCapture = true;
  let reported = false;
  const tracks = () => [...document.querySelectorAll('video track')]
    .filter(t => ['subtitles', 'captions'].includes(t.kind) && /^https:\/\//.test(t.src))
    .map(t => ({url: t.src, label: t.label, languageCode: t.srclang, isDefault: t.default}));
  const send = async (url, format, body = '') => {
    if (reported || !/^https:\/\//.test(url)) return;
    if (/SAMPLE-AES|KEYFORMAT="(?!identity)/.test(body)) return;
    reported = true;
    // Let the provider finish declaring optional sidecar tracks.
    await new Promise(r => setTimeout(r, 150));
    const bridge = window.flutter_inappwebview;
    if (bridge) await bridge.callHandler('hourtvOpenPlayerMedia', {
      url, format, subtitles: tracks(), origin: location.origin,
    });
    document.querySelectorAll('video').forEach(v => v.pause());
  };
  const inspect = (url, body) => {
    if (typeof body !== 'string' || !body.trimStart().startsWith('#EXTM3U')) return;
    // Subtitle-only playlists belong to the media source, not a video variant.
    if (!body.includes('#EXT-X-STREAM-INF') && /\.(?:vtt|webvtt)(?:[?\s]|$)/i.test(body)) return;
    send(url, 'hls', body).catch(() => {});
  };
  const fetchOriginal = window.fetch;
  window.fetch = async function (...args) {
    const response = await fetchOriginal.apply(this, args);
    const type = response.headers.get('content-type') || '';
    if (response.ok && (/mpegurl|text\/plain/.test(type) || /\.m3u8(?:\?|$)/i.test(response.url))) {
      response.clone().text().then(body => inspect(response.url, body)).catch(() => {});
    }
    return response;
  };
  const openOriginal = XMLHttpRequest.prototype.open;
  XMLHttpRequest.prototype.open = function (...args) {
    this.addEventListener('load', () => {
      if (this.status === 200) {
        try {
          if (!this.responseType || this.responseType === 'text') inspect(this.responseURL, this.responseText);
          else if (this.response instanceof ArrayBuffer && this.response.byteLength <= 2097152) {
            inspect(this.responseURL, new TextDecoder().decode(this.response));
          }
        } catch (_) {}
      }
    });
    return openOriginal.apply(this, args);
  };
  let attempts = 0;
  const probe = setInterval(() => {
    if (reported || ++attempts > 60) { clearInterval(probe); return; }
    const videos = [...document.querySelectorAll('video')];
    for (const video of videos) {
      const url = video.currentSrc || video.src;
      // Codec probes/blank videos are not the selected movie. Wait for a real
      // visible media element with metadata before accepting a direct MP4.
      if (video.readyState >= 1 && video.getClientRects().length &&
          /^https:\/\//.test(url) && /\.mp4(?:\?|$)/i.test(url)) send(url, 'mp4').catch(() => {});
      video.muted = true;
      Promise.resolve(video.play()).catch(() => {});
    }
    const play = [...document.querySelectorAll('button[aria-label="Play"], [data-plyr="play"], .plyr__control--overlaid')]
      .find(b => b.getClientRects().length && !b.disabled);
    play?.click();
  }, 350);
})();
