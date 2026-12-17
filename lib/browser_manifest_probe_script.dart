const browserManifestProbeScript = r'''

  const xmlResources = new Map();
  let manifestProbeRunning = false;
  const dashManifestResource = (name, type) =>
    /^application\/dash\+xml(?:\s*;|$)/i.test(type || '') ||
    /\.mpd(?:[?#]|$)/i.test(name || '');
  const rememberXmlResource = (entry) => {
    const dash = dashManifestResource(entry.name, entry.contentType);
    if ((!dash && !/^(?:text|application)\/xml(?:\s*;|$)/i.test(entry.contentType || '')) ||
        !['fetch', 'xmlhttprequest'].includes(entry.initiatorType) ||
        (entry.responseStatus && entry.responseStatus !== 200)) return;
    const uri = urlFor(entry.name);
    if (!uri || xmlResources.has(uri.href) || xmlResources.size >= 8) return false;
    xmlResources.set(uri.href, {dash, tried:false});
    return true;
  };

  const segmentBaseCodecs = {
    'video/mp4': new Set(['avc1', 'avc3', 'hvc1', 'hev1', 'av01', 'vp09']),
    'video/webm': new Set(['vp8', 'vp08', 'vp9', 'vp09', 'av01']),
    'audio/mp4': new Set(['mp4a', 'opus']),
    'audio/webm': new Set(['opus', 'vorbis']),
  };

  // A static single-period SegmentBase track is a complete, seekable file.
  // Keep ordinary DASH (templates/lists and live streams) on the normal path.
  const singleFileDashTracks = (manifest, url) => {
    const children = (node, name) => [...node.children].filter((n) => n.localName === name);
    const periods = children(manifest, 'Period');
    if ((manifest.getAttribute('type') || 'static') !== 'static' || periods.length !== 1 ||
        !['', 'PT0S'].includes(periods[0].getAttribute('start') || '')) return null;
    const origin = new URL(url).origin;
    const tracks = {video: [], audio: []};
    for (const set of children(periods[0], 'AdaptationSet')) {
      for (const rep of children(set, 'Representation')) {
        const nodes = [manifest, periods[0], set, rep];
        if (nodes.some((n) => children(n, 'SegmentTemplate').length ||
            children(n, 'SegmentList').length || n.getAttribute('xml:base'))) continue;
        const declaredType = rep.getAttribute('mimeType') || set.getAttribute('mimeType') || '';
        const type = declaredType.split(';', 1)[0].trim().toLowerCase();
        const codec = (rep.getAttribute('codecs') || set.getAttribute('codecs') || '')
          .trim().toLowerCase();
        const family = codec.split('.', 1)[0];
        const allowed = segmentBaseCodecs[type];
        if (!allowed?.has(family) || !/^[a-z0-9][a-z0-9.-]*$/.test(codec)) continue;
        const video = type.startsWith('video/');
        const base = children(rep, 'SegmentBase')[0];
        if (!base || base.getAttribute('presentationTimeOffset') > 0 ||
            !/^\d+-\d+$/.test(base.getAttribute('indexRange') || '') ||
            children(base, 'Initialization').some((n) => n.hasAttribute('sourceURL'))) continue;
        let target = new URL(url);
        let valid = true;
        for (const n of nodes) {
          const urls = children(n, 'BaseURL');
          if (urls.length > 1 || (n === rep && urls.length !== 1)) { valid = false; break; }
          if (urls.length) {
            try { target = new URL(urls[0].textContent.trim(), target); }
            catch (_) { valid = false; break; }
          }
          if (target.origin !== origin || target.username || target.password) { valid = false; break; }
        }
        if (!valid || target.href === url || target.href.length > 8192) continue;
        target.hash = '';
        const height = Number(rep.getAttribute('height')) || 0;
        const bandwidth = Number(rep.getAttribute('bandwidth')) || 0;
        (video ? tracks.video : tracks.audio).push({url: target.href, height, bandwidth, family});
      }
    }
    if (!tracks.video.length || !tracks.audio.length) return null;
    // Prefer a moderate resolution for the first frame, without downloading a file.
    const moderate = tracks.video.filter((track) => track.height > 0 && track.height <= 720);
    const pool = moderate.length ? moderate : tracks.video;
    const avc = pool.filter((track) => track.family === 'avc1' || track.family === 'avc3');
    const video = (avc.length ? avc : pool).sort(moderate.length
      ? (a, b) => b.height - a.height || b.bandwidth - a.bandwidth
      : (a, b) => a.bandwidth - b.bandwidth)[0];
    const audio = tracks.audio.find((track) => track.family === 'mp4a') || tracks.audio[0];
    return {video: video.url, audio: audio.url};
  };

  // Older WebViews omit Resource Timing's MIME type. Read only response
  // headers that the page can already see; don't clone or consume its body.
  const installManifestResponseObserver = () => {
    const timing = window.PerformanceResourceTiming?.prototype;
    if (timing && 'contentType' in timing) return;
    const inspect = (name, contentType, responseStatus, initiatorType, start) => {
      syncRoute();
      if (start < routeBegan) return;
      if (rememberXmlResource({name, contentType, responseStatus, initiatorType})) schedule();
    };
    const fetch = window.fetch;
    window.fetch = function (...args) {
      const start = performance.now();
      const result = Reflect.apply(fetch, this, args);
      result.then((r) => {
        if (r.ok) inspect(r.url, r.headers.get('Content-Type'), r.status, 'fetch', start);
      }).catch(() => {});
      return result;
    };
    const send = XMLHttpRequest.prototype.send;
    XMLHttpRequest.prototype.send = function (...args) {
      const start = performance.now();
      const done = () => {
        try {
          if (this.status === 200) {
            inspect(this.responseURL, this.getResponseHeader('Content-Type'), this.status, 'xmlhttprequest', start);
          }
        } catch (_) {}
      };
      this.addEventListener('loadend', done, {once: true});
      try {
        return Reflect.apply(send, this, args);
      } catch (error) {
        this.removeEventListener('loadend', done);
        throw error;
      }
    };
  };

  const publicDashManifest = async (url) => {
    const limit = 256 * 1024;
    const response = await fetch(url, {
      credentials:'omit', cache:'force-cache', signal:AbortSignal.timeout(3500),
    });
    if (!response.ok || !response.body) return false;
    const reader = response.body.getReader();
    const decoder = new TextDecoder();
    let text = '', size = 0;
    try {
      for (;;) {
        const {done, value} = await reader.read();
        if (done) { text += decoder.decode(); break; }
        size += value.byteLength;
        if (size > limit) return false;
        text += decoder.decode(value, {stream:true});
      }
      if (/<!DOCTYPE/i.test(text)) return false;
      const parsed = new DOMParser().parseFromString(text, 'application/xml');
      if (parsed.documentElement?.localName !== 'MPD' ||
          parsed.getElementsByTagNameNS('*', 'ContentProtection').length ||
          parsed.getElementsByTagName('parsererror').length) return false;
      const manifestUrl = urlFor(response.url);
      return {tracks: manifestUrl?.origin === urlFor(url)?.origin
        ? singleFileDashTracks(parsed.documentElement, manifestUrl.href) : null};
    } finally {
      await reader.cancel().catch(() => {});
    }
  };

  const probeOpaqueManifest = (videos) => {
    if (manifestProbeRunning || backgrounded || mounted || mediaLock || !xmlResources.size) return;
    const candidates = videos.filter((video) => video.currentSrc.startsWith('blob:') &&
      usable(video) && !protectedVideo(video));
    if (candidates.length !== 1) return;
    const video = candidates[0];
    const pending = [...xmlResources].filter(([, entry]) => !entry.tried);
    const candidate = pending.find(([, entry]) => entry.dash) || pending[0];
    if (!candidate) return;
    const [url, entry] = candidate, epoch = routeBegan, blob = video.currentSrc;
    entry.tried = true;
    manifestProbeRunning = true;
    publicDashManifest(url).then((manifest) => {
      syncRoute();
      if (manifest && epoch === routeBegan && video.isConnected &&
          video.currentSrc === blob && !protectedVideo(video)) {
        const item = remember(url, '', 'application/dash+xml', true, video, 2);
        if (item && manifest.tracks) item.dashTracks = manifest.tracks;
      }
    }).catch(() => {}).finally(() => {
      manifestProbeRunning = false;
      schedule();
    });
  };

''';
