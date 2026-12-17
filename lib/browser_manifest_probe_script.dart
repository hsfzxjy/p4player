const browserManifestProbeScript = r'''

  const probeResources = new Map(), verifiedBlobs = new Map(), hlsChildren = new Set();
  let manifestProbeRunning = false;
  const hlsMime = /^(?:application\/(?:vnd\.apple\.mpegurl|x-mpegurl|mpegurl)|audio\/(?:x-)?mpegurl)(?:\s*;|$)/i;
  const fetchRequest = (kind) => kind === 'fetch' || kind === 'xmlhttprequest';
  const resourceKind = (name, type = '') => {
    if (/^application\/dash\+xml(?:\s*;|$)/i.test(type) || /\.mpd(?:[?#]|$)/i.test(name)) return 'dash';
    if (hlsMime.test(type) || /\.m3u8(?:[?#]|$)/i.test(name)) return 'hls';
    if (/^(?:text|application)\/xml(?:\s*;|$)/i.test(type)) return 'xml';
    if (/^video\/mp4(?:\s*;|$)/i.test(type)) return 'mp4';
    return '';
  };
  const rememberProbeResource = (entry, kind) => {
    if (!kind || !fetchRequest(entry.initiatorType) ||
        (entry.responseStatus && entry.responseStatus !== 200)) return false;
    const uri = urlFor(entry.name);
    if (!uri || hlsChildren.has(uri.href)) return false;
    const existing = probeResources.get(uri.href);
    if (existing) {
      // Timing can arrive before the exposed response MIME is known.
      if (existing.kind !== 'xml' || !['hls', 'dash'].includes(kind)) return false;
    } else {
      const group = (value) => value === 'hls' || value === 'dash' ? 'adaptive' : value;
      const count = [...probeResources.values()].filter((item) => group(item.kind) === group(kind)).length;
      if (count >= (kind === 'xml' ? 4 : kind === 'mp4' ? 6 : 12)) return false;
    }
    probeResources.set(uri.href, {kind, tried: false});
    return true;
  };

  const observedSourceCurrent = (url) => {
    const source = verifiedBlobs.get(url);
    return !source || (source.video.isConnected && source.video.currentSrc === source.blob);
  };

  const hlsLeaf = (item) => item.priority < 3 && hlsChildren.has(item.url);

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

  // Resource Timing may hide MIME information without Timing-Allow-Origin,
  // even when Fetch/XHR can read the response headers under CORS. Don't copy
  // request headers or clone/consume any response sent to the page.
  const installManifestResponseObserver = () => {
    const inspect = (name, type, status, initiatorType, start) => {
      if (status !== 200) return;
      const kind = resourceKind(name, type || '');
      if (!kind) return;
      syncRoute();
      if (start < routeBegan) return;
      if (rememberProbeResource({name, responseStatus: status, initiatorType}, kind)) schedule();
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

  const readPublicPlaylist = async (url) => {
    const limit = 256 * 1024;
    const response = await fetch(url, {
      credentials:'omit', cache:'force-cache', signal:AbortSignal.timeout(3500),
    });
    if (!response.ok || !response.body) return null;
    const reader = response.body.getReader();
    const decoder = new TextDecoder();
    let text = '', size = 0;
    try {
      for (;;) {
        const {done, value} = await reader.read();
        if (done) return {text: text + decoder.decode(), url: response.url};
        size += value.byteLength;
        if (size > limit) return null;
        text += decoder.decode(value, {stream:true});
      }
    } finally {
      reader.cancel().catch(() => {});
    }
  };

  const hlsPlaylist = (text, base) => {
    const lines = text.split(/\r?\n/).map((line) => line.trim());
    if (lines[0] !== '#EXTM3U' ||
        lines.some((line) => /^#EXT-X-(?:SESSION-)?KEY:/i.test(line) &&
          !/[:,]\s*METHOD=NONE(?:,|$)/i.test(line))) return null;
    const children = new Set(), muxed = [];
    let variant = '', master = false, media = false;
    const root = urlFor(base);
    const child = (value) => {
      if (!value) return null;
      try {
        const uri = urlFor(new URL(value, base).href);
        if (!uri || uri.href === base) return null;
        children.add(uri.href);
        return uri;
      } catch (_) { return null; }
    };
    for (const line of lines) {
      if (line.startsWith('#EXT-X-STREAM-INF:')) {
        variant = line;
        master = true;
      } else if (line.startsWith('#EXT-X-MEDIA:') || line.startsWith('#EXT-X-I-FRAME-STREAM-INF:')) {
        child(/[:,]\s*URI="([^"]+)"/.exec(line)?.[1]);
      } else if (line.startsWith('#EXTINF:')) {
        media = true;
      } else if (variant && line && !line.startsWith('#')) {
        const uri = child(line);
        const codecs = /[:,]\s*CODECS="([^"]+)"/.exec(variant)?.[1] || '';
        const height = Number(/[:,]\s*RESOLUTION=\d+x(\d+)/.exec(variant)?.[1]);
        const bitrate = Number(/[:,]\s*BANDWIDTH=(\d+)/.exec(variant)?.[1]);
        // Do not discard separate audio, subtitle, or caption renditions.
        if (uri?.protocol === 'https:' && uri.origin === root?.origin &&
            height > 0 && bitrate > 0 &&
            !/[:,]\s*(?:AUDIO|VIDEO|SUBTITLES|CLOSED-CAPTIONS)="[^"]+"/.test(variant) &&
            /(?:^|,)\s*(?:avc[13]|hev1|hvc1|av01|vp09)(?:[.,]|$)/i.test(codecs) &&
            /(?:^|,)\s*(?:mp4a|ac-3|ec-3|opus)(?:[.,]|$)/i.test(codecs)) {
          muxed.push({url: uri.href, height, bitrate});
        }
        variant = '';
      }
    }
    if (master && children.size) {
      const moderate = muxed.filter((item) => item.height <= 720);
      const preferred = (moderate.length ? moderate : muxed).sort((a, b) =>
        moderate.length ? b.height - a.height || a.bitrate - b.bitrate : a.bitrate - b.bitrate)[0];
      return {children, variant: preferred?.url};
    }
    return media && lines.some((line) => line.startsWith('#EXT-X-TARGETDURATION:')) ? {children} : null;
  };

  const publicMediaCandidate = async (url, kind) => {
    if (kind === 'mp4') {
      const format = await publicStandaloneMp4(url);
      return format ? {type:'video/mp4', format} : null;
    }
    const result = await readPublicPlaylist(url);
    if (!result) return null;
    if (kind === 'hls') {
      const playlist = hlsPlaylist(result.text, result.url);
      if (!playlist) return null;
      let hlsVariant;
      if (playlist.variant && urlFor(playlist.variant)?.origin === urlFor(url)?.origin) {
        try {
          const leaf = await readPublicPlaylist(playlist.variant);
          if (leaf && urlFor(leaf.url)?.origin === urlFor(url)?.origin &&
              hlsPlaylist(leaf.text, leaf.url)?.children.size === 0) hlsVariant = playlist.variant;
        } catch (_) {}
      }
      return {type:'application/vnd.apple.mpegurl', format:'hls',
        children: playlist.children, hlsVariant};
    }
    if (/<!DOCTYPE/i.test(result.text)) return null;
    const parsed = new DOMParser().parseFromString(result.text, 'application/xml');
    if (parsed.documentElement?.localName !== 'MPD' ||
        parsed.getElementsByTagNameNS('*', 'ContentProtection').length ||
        parsed.getElementsByTagName('parsererror').length) return null;
    const manifestUrl = urlFor(result.url);
    const sameOrigin = manifestUrl?.origin === urlFor(url)?.origin;
    const tracks = sameOrigin ? singleFileDashTracks(parsed.documentElement, manifestUrl.href) : null;
    return {type:'application/dash+xml', tracks,
      projectedDash: sameOrigin && !tracks ? projectedDashTracks(parsed.documentElement, manifestUrl.href) : null};
  };

  const probeOpaqueMedia = (videos) => {
    if (manifestProbeRunning || backgrounded || mounted || mediaLock || !probeResources.size) return;
    const candidates = videos.filter((video) => video.currentSrc.startsWith('blob:') &&
      usable(video) && !protectedVideo(video));
    if (candidates.length !== 1) return;
    const video = candidates[0];
    const pending = [...probeResources].filter(([url, entry]) => !entry.tried && !hlsChildren.has(url));
    const candidate = pending.find(([, entry]) => entry.kind === 'hls' || entry.kind === 'dash') ||
      pending.find(([, entry]) => entry.kind === 'mp4') || pending[0];
    if (!candidate) return;
    const [url, entry] = candidate, epoch = routeBegan, blob = video.currentSrc;
    entry.tried = true;
    manifestProbeRunning = true;
    publicMediaCandidate(url, entry.kind).then((source) => {
      syncRoute();
      if (source && epoch === routeBegan && video.isConnected &&
          video.currentSrc === blob && !protectedVideo(video)) {
        const item = remember(url, '', source.type, true, video, 2);
        if (!item) return;
        if (source.tracks) item.dashTracks = source.tracks;
        if (source.projectedDash) item.projectedDash = source.projectedDash;
        if (source.format) item.format = source.format;
        if (source.hlsVariant) item.hlsVariant = source.hlsVariant;
        verifiedBlobs.set(url, {video, blob});
        for (const child of source.children || []) {
          if (child !== url && hlsChildren.size < 64) hlsChildren.add(child);
        }
      }
    }).catch(() => {}).finally(() => {
      manifestProbeRunning = false;
      schedule();
    });
  };

''';
