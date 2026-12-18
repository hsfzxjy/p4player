const browserVideoDetailsScript = r'''
  const videoDetails = (element) => {
    const v = element?.matches?.('video') ? element : null;
    const clean = (x, max = 600) => typeof x === 'string'
      ? x.replace(/\s+/g, ' ').trim().slice(0, max) : '';
    const noise = /(?:^|[\s_-])(?:ads?|advert\w*|sponsor\w*|cookie\w*|recommend\w*|related\w*|share\w*|paywall|comment\w*|promo\w*)(?:$|[\s_-])/i;
    const skip = (node) => {
      for (let i = 0; node && i < 10; i++, node = node.parentElement) {
        if (node.matches?.('nav,aside,footer,form,button,[hidden],[aria-hidden=true],[role=navigation],[role=banner],[role=complementary]') ||
            noise.test((node.id || '') + ' ' + (node.getAttribute?.('class') || ''))) return true;
      }
      return false;
    };
    const meta = (key) => clean(document.querySelector('meta[property="' + key + '"],meta[name="' + key + '"]')?.content);
    const figure = v?.closest('figure');
    const caption = clean(figure?.querySelector('figcaption')?.textContent);
    const scope = element?.closest?.('article,main,[role=main]');
    const pageTitle = clean(meta('og:title') || document.title);
    let schema = null;
    for (const script of [...document.querySelectorAll('script[type="application/ld+json"]')].slice(0, 12)) {
      if (script.textContent.length > 96000) continue;
      try {
        const data = JSON.parse(script.textContent);
        const roots = Array.isArray(data) ? data : [data, ...(Array.isArray(data?.['@graph']) ? data['@graph'] : [])];
        const candidates = roots.slice(0, 64).flatMap(x => [x, x?.video]).filter(x =>
          (x?.['@type'] === 'VideoObject' || (Array.isArray(x?.['@type']) && x['@type'].includes('VideoObject'))));
        const matched = v && candidates.find(x => urlFor(x.contentUrl) && urlFor(x.contentUrl).href === urlFor(v.currentSrc || v.src)?.href);
        if (matched || (candidates.length === 1 && document.querySelectorAll('video').length <= 1)) {
          schema = matched || candidates[0]; break;
        }
      } catch (_) {}
    }
    const labelled = (v?.getAttribute('aria-labelledby') || '').split(/\s+/).slice(0, 4)
      .map(id => document.getElementById(id)?.innerText || '').join(' ');
    const label = clean(v?.getAttribute('aria-label') || labelled.trim() || v?.title);
    const cueText = [];
    for (const track of Array.from(v?.textTracks || []).slice(0, 4)) {
      if (!['captions', 'subtitles', 'descriptions'].includes(track.kind)) continue;
      const cues = track.activeCues?.length ? track.activeCues : track.cues;
      for (let i = 0; i < Math.min(cues?.length || 0, 4); i++) {
        const text = clean(cues[i]?.text?.replace(/<[^>]*>/g, ''));
        if (text.length >= 12) cueText.push(text);
      }
    }
    const nearest = [];
    let area = element?.parentElement;
    for (let depth = 0; area && depth < 4 && area !== document.body; area = area.parentElement, depth++) {
      if (skip(area) || area.querySelectorAll('video').length > 1) continue;
      const rect = element.getBoundingClientRect();
      for (const node of [...area.querySelectorAll('h1,h2,h3,p,figcaption,[itemprop=description]')].slice(0, 80)) {
        if (skip(node) || node.closest('figure') && node.closest('figure') !== figure) continue;
        const b = node.getBoundingClientRect();
        if (!b.width || !b.height) continue;
        const distance = Math.max(0, rect.top - b.bottom, b.top - rect.bottom);
        if (distance > 800) continue;
        const text = clean(node.innerText);
        if (text.length < (node.matches('h1,h2,h3,figcaption') ? 4 : 28)) continue;
        nearest.push({text, heading: node.matches('h1,h2,h3'), distance: distance + depth * 30});
      }
    }
    nearest.sort((a,b) => a.distance - b.distance);
    const articleTitle = [...(scope?.querySelectorAll('h1') || [])].find(x => !skip(x));
    const heading = clean(articleTitle?.innerText) || nearest.find(x => x.heading)?.text;
    const title = [clean(schema?.name), label, caption, heading, pageTitle]
      .find(x => x && !/^(?:video|play(?: video)?|player|untitled|播放(?:视频)?|视频)$/i.test(x));
    const context = [];
    const seen = new Set([title?.toLowerCase()]);
    for (const part of [caption, heading, pageTitle, clean(schema?.description),
        ...nearest.map(x => x.text), ...cueText, meta('og:description'), meta('description')]) {
      if (!part || seen.has(part.toLowerCase()) ||
          /^(?:advertisement|sponsored|广告|扫码|免责声明|点击下载)(?:\s|[：:]|$)/i.test(part)) continue;
      seen.add(part.toLowerCase());
      context.push(part);
      if (context.length >= 12) break;
    }
    const thumb = v?.poster || (Array.isArray(schema?.thumbnailUrl) ? schema.thumbnailUrl[0] : schema?.thumbnailUrl)
      || (document.querySelectorAll('video').length <= 1 ? meta('og:image') : '');
    return {title, context, thumbnail: urlFor(thumb)?.href, width: v?.videoWidth, height: v?.videoHeight,
      durationMs: Number.isFinite(v?.duration) ? Math.round(v.duration * 1000) : null};
  };
  const safeVideoDetails = (element) => { try { return videoDetails(element); } catch (_) { return null; } };
  window.__p4playerReadVideoDetails = (ids) => {
    const cache = new Map();
    return ids.slice(0, 100).map(id => {
      if (!cache.has(id)) {
        const element = anchors.get(id);
        cache.set(id, element?.isConnected ? safeVideoDetails(element) : null);
      }
      return cache.get(id);
    });
  };
''';
