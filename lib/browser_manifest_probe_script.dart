const browserManifestProbeScript = r'''

  const xmlResources = new Map();
  let manifestProbeRunning = false;
  const rememberXmlResource = (entry) => {
    if (!/^(?:text|application)\/xml(?:;|$)/i.test(entry.contentType || '') ||
        !['fetch', 'xmlhttprequest'].includes(entry.initiatorType) ||
        (entry.responseStatus && entry.responseStatus !== 200)) return;
    const uri = urlFor(entry.name);
    if (!uri || xmlResources.has(uri.href) || xmlResources.size >= 8) return false;
    xmlResources.set(uri.href, false);
    return true;
  };

  const isPublicDashManifest = async (url) => {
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
      return parsed.documentElement?.localName === 'MPD' &&
        !parsed.getElementsByTagNameNS('*', 'ContentProtection').length &&
        !parsed.getElementsByTagName('parsererror').length;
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
    const candidate = [...xmlResources].find(([, tried]) => !tried);
    if (!candidate) return;
    const [url] = candidate, epoch = routeBegan, blob = video.currentSrc;
    xmlResources.set(url, true);
    manifestProbeRunning = true;
    isPublicDashManifest(url).then((ok) => {
      syncRoute();
      if (ok && epoch === routeBegan && video.isConnected &&
          video.currentSrc === blob && !protectedVideo(video)) {
        remember(url, '', 'application/dash+xml', true, video, 2);
      }
    }).catch(() => {}).finally(() => {
      manifestProbeRunning = false;
      schedule();
    });
  };

''';
