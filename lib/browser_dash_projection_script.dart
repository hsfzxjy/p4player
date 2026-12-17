const browserDashProjectionScript = r'''
  // The DASH demuxer opens every representation before it can select tracks.
  // Describe a small static, numbered-segment subset for a native re-projection.
  const projectedDashTracks = (manifest, url) => {
    const original = urlFor(url);
    const children = (node, tag) => [...node.children].filter((n) => n.localName === tag);
    const periods = children(manifest, 'Period');
    const duration = manifest.getAttribute('mediaPresentationDuration') || '';
    if (original?.protocol !== 'https:' ||
        (manifest.getAttribute('type') || 'static') !== 'static' ||
        periods.length !== 1 || !['', 'PT0S'].includes(periods[0].getAttribute('start') || '') ||
        (periods[0].getAttribute('duration') || duration) !== duration ||
        !/^PT(?=\d)(?:\d+H)?(?:\d+M)?(?:\d+(?:\.\d+)?S)?$/.test(duration)) return null;
    const period = periods[0];
    const sets = children(period, 'AdaptationSet');
    const tracks = {video: [], audio: []};
    const types = new Set();
    for (const set of sets) {
      const repList = children(set, 'Representation');
      if (!repList.length) return null;
      const mime = set.getAttribute('mimeType') || repList[0].getAttribute('mimeType') || '';
      const type = mime.split('/')[0];
      if (mime !== 'video/mp4' && mime !== 'audio/mp4' || types.has(type)) return null;
      types.add(type);
      for (const rep of repList) {
        const nodes = [manifest, period, set, rep];
        let base = original, valid = true;
        const template = {};
        for (const node of nodes) {
          const urls = children(node, 'BaseURL');
          const templates = children(node, 'SegmentTemplate');
          if (node.getAttribute('xml:base') || urls.length > 1 || templates.length > 1 ||
              children(node, 'SegmentBase').length || children(node, 'SegmentList').length ||
              [...node.attributes].some((attribute) => attribute.name.startsWith('xlink:'))) {
            valid = false; break;
          }
          if (urls.length) {
            try { base = new URL(urls[0].textContent.trim(), base); }
            catch (_) { valid = false; break; }
            if (base.origin !== original.origin || base.username || base.password ||
                base.search || base.hash) { valid = false; break; }
          }
          const t = templates[0];
          if (!t) continue;
          if (t.children.length || t.hasAttribute('endNumber') ||
              Number(t.getAttribute('presentationTimeOffset') || 0) !== 0) {
            valid = false; break;
          }
          for (const name of ['media', 'initialization', 'timescale', 'duration', 'startNumber']) {
            if (t.hasAttribute(name)) template[name] = t.getAttribute(name);
          }
        }
        const id = rep.getAttribute('id') || '';
        const bandwidth = Number(rep.getAttribute('bandwidth'));
        const codec = (rep.getAttribute('codecs') || set.getAttribute('codecs') || '').toLowerCase();
        if (!valid || (rep.getAttribute('mimeType') || mime) !== mime ||
            !/^[a-zA-Z0-9._-]{1,120}$/.test(id) || !/^[a-z0-9][a-z0-9.-]*$/.test(codec) ||
            !segmentBaseCodecs[mime].has(codec.split('.')[0]) ||
            !Number.isSafeInteger(bandwidth) || bandwidth <= 0) continue;
        const templateUrl = (value, numbered) => {
          if (!value || value.length > 1024) return null;
          const replaced = value.replaceAll('$RepresentationID$', id).replaceAll('$Bandwidth$', bandwidth);
          if (numbered !== /\$Number(?:%0[1-9]d)?\$/.test(replaced) ||
              replaced.replace(/\$Number(?:%0[1-9]d)?\$/, '').includes('$')) return null;
          try {
            const uri = new URL(replaced, base);
            return uri.origin === original.origin && !uri.username && !uri.password &&
              !uri.search && !uri.hash ? uri.href : null;
          } catch (_) { return null; }
        };
        const media = templateUrl(template.media, true);
        const init = templateUrl(template.initialization, false);
        const timescale = Number(template.timescale || 1), durationTicks = Number(template.duration);
        const first = Number(template.startNumber || 1);
        const height = Number(rep.getAttribute('height') || 0);
        const width = Number(rep.getAttribute('width') || 0);
        if (!media || !init || ![timescale, durationTicks, first, height, width].every(Number.isSafeInteger) ||
            timescale <= 0 || durationTicks <= 0 || first < 0 ||
            (type === 'video' && (height <= 0 || width <= 0))) continue;
        tracks[type].push({media, init, mime, codec, width, height,
          bandwidth, timescale, duration: durationTicks, first});
      }
    }
    // A one-representation manifest gains nothing from re-projection.
    if (!tracks.video.length || (types.has('audio') && !tracks.audio.length) ||
        tracks.video.length <= 1 && tracks.audio.length <= 1) return null;
    const moderate = tracks.video.filter((track) => track.height <= 720);
    const pool = moderate.length ? moderate : tracks.video;
    const avc = pool.filter((track) => /^avc[13]\./.test(track.codec));
    const video = (avc.length ? avc : pool).sort(moderate.length
      ? (a, b) => b.height - a.height || a.bandwidth - b.bandwidth
      : (a, b) => a.bandwidth - b.bandwidth)[0];
    const mainAudio = tracks.audio.find((track) => /^mp4a\./.test(track.codec)) || tracks.audio[0];
    return {duration, video, audio: mainAudio ?? null};
  };
''';
