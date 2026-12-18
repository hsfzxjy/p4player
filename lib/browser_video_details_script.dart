const browserVideoDetailsScript = r'''
  // Bridge-only title rank; never stored in favorite records or sent to sync.
  const rankedVideoTitle = (details) => {
    const title = typeof details?.title === 'string' ? details.title.trim().slice(0, 240) : '';
    return title && Number.isFinite(details.titleRank) && details.titleRank >= 46 && details.titleRank <= 112
      ? {title, titleRank: details.titleRank} : {};
  };

  const mergeVideoDetails = (outer, child) => {
    if (!child) return outer;
    const a = rankedVideoTitle(outer);
    const b = rankedVideoTitle(child);
    return {...child, title: undefined, titleRank: undefined,
      ...((b.titleRank || 0) >= (a.titleRank || 0) ? b : a),
      thumbnail: child.thumbnail || outer?.thumbnail,
      context: [...(Array.isArray(child.context) ? child.context.slice(0, 24) : []),
        ...(outer?.context || [])].slice(0, 24)};
  };

  const videoDetails = (element, batch = {}, source = null) => {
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
    const hasOneMedia = (area) => {
      const media = area === document ? (batch.media ??= document.querySelectorAll('video,iframe')) :
        area?.querySelectorAll('video,iframe');
      if (!media) return false;
      // Treat very large or ambiguous scopes conservatively.
      const local = [...Array.prototype.slice.call(media, 0, 32)].filter(node => !skip(node));
      return media.length <= 32 && local.length === 1 && local[0] === element;
    };
    const single = hasOneMedia(document);
    const figure = element?.closest?.('figure');
    const captionNode = figure?.querySelector(':scope > figcaption');
    const caption = hasOneMedia(figure) && captionNode && !skip(captionNode) ? clean(captionNode.innerText) : '';
    const scope = element?.closest?.('article,main,[role=main]') || (single ? document.body : null);
    const pageTitle = clean(meta('og:title') || document.title);
    const schemas = batch.schemas ??= [];
    if (!batch.readSchema) for (const script of Array.prototype.slice.call(document.querySelectorAll('script[type="application/ld+json"]'), 0, 12)) {
      if (script.textContent.length > 96000) continue;
      try {
        const queue = [JSON.parse(script.textContent)];
        // Traverse known containers, not arbitrary strings or keys.
        for (let i = 0; i < queue.length && i < 64; i++) {
          const node = queue[i];
          if (!node || typeof node !== 'object') continue;
          if (Array.isArray(node)) queue.push(...node.slice(0, 24));
          else {
            if ([node['@type']].flat().some(type => typeof type === 'string' &&
                /^(?:https?:\/\/schema\.org\/)?VideoObject$/.test(type))) schemas.push(node);
            queue.push(node['@graph'], node.video, node.mainEntity, node.subjectOf);
          }
        }
      } catch (_) {}
    }
    batch.readSchema = true;
    const direct = v ? urlFor(v.currentSrc || v.getAttribute('src')) : null;
    const frameUrl = element?.matches?.('iframe') ? urlFor(element.getAttribute('src')) : null;
    const sourceMatches = (schema, key, url) => url && [].concat(schema[key] || []).slice(0, 8)
      .some(value => urlFor(value)?.href === url.href);
    const linked = schemas.filter(x => sourceMatches(x, 'contentUrl', direct) || sourceMatches(x, 'embedUrl', frameUrl));
    const schema = linked.find(x => clean(x.name)) || linked[0] ||
      (single && schemas.length === 1 && !(direct && schemas[0].contentUrl) &&
        !(frameUrl && schemas[0].embedUrl) ? schemas[0] : null);
    const labelled = (v?.getAttribute('aria-labelledby') || '').split(/\s+/).filter(Boolean).slice(0, 4)
      .map(id => (v.getRootNode().getElementById?.(id) || document.getElementById(id)))
      .filter(node => node && !skip(node))
      .map(node => node.innerText || '').join(' ');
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
    const visited = new Set();
    const mediaBox = element.getBoundingClientRect();
    const section = element.closest('article,section,figure,[role=region]');
    let area = element?.parentElement;
    for (let depth = 0; area && depth < 4 && area !== document.body; area = area.parentElement, depth++) {
      if (skip(area) || !hasOneMedia(area)) continue;
      for (const node of Array.prototype.slice.call(area.querySelectorAll('h1,h2,h3,p,figcaption,[itemprop=description]'), 0, 80)) {
        if (visited.has(node)) continue;
        visited.add(node);
        if (skip(node)) continue;
        const nodeSection = node.closest('article,section,figure,[role=region]');
        if (nodeSection && !nodeSection.contains(element) &&
            (!section || !nodeSection.contains(section))) continue;
        const b = node.getBoundingClientRect();
        if (!b.width || !b.height) continue;
        const distance = Math.max(0, mediaBox.top - b.bottom, b.top - mediaBox.bottom);
        if (distance > 800) continue;
        const text = clean(node.innerText);
        const heading = node.matches('h1,h2,h3');
        if (!text || (!heading && !node.matches('figcaption') && text.length < 28)) continue;
        nearest.push({text, node, heading, distance: distance + depth * 30, depth});
      }
    }
    nearest.sort((a,b) => a.distance - b.distance);
    const articleTitles = hasOneMedia(scope)
      ? Array.prototype.slice.call(scope.querySelectorAll('h1'), 0, 16).filter(node => {
        if (skip(node)) return false;
        const region = node.closest('article,section,figure,[role=region]');
        const box = node.getBoundingClientRect();
        return (!region || region.contains(element)) && box.width && box.height;
      }) : [];
    const articleTitle = articleTitles.length === 1 ? articleTitles[0] : null;
    const key = (value) => value.normalize('NFKC').toLowerCase().replace(/[\s\p{P}\p{S}]+/gu, '');
    const brand = key(meta('og:site_name'));
    const unbrand = (value) => {
      if (!brand) return value;
      // Only remove a suffix confirmed by an explicit site-name declaration.
      const suffix = [...value.matchAll(/\s+[|·–—:-]\s+|\s*[|｜]\s*/gu)].at(-1);
      return suffix && key(value.slice(suffix.index + suffix[0].length)) === brand
        ? value.slice(0, suffix.index).trimEnd() : value;
    };
    const candidates = [];
    const add = (value, family, rank, page = false) => {
      const original = clean(value, 240);
      const title = page ? unbrand(original) : original;
      const normalized = key(title);
      if (!normalized || (page && normalized === brand) || /^(?:https?:\/\/|blob:|data:)/i.test(title)) return;
      candidates.push({title, normalized, family, rank});
    };
    if (!skip(element)) {
      add(schema?.name, 'schema', linked.includes(schema) ? 100 : 63);
      const urls = new Set([direct?.href, frameUrl?.href, urlFor(source)?.href].filter(Boolean));
      const declared = inlineVideoTitle(element, urls, hasOneMedia, {
        titles: [document.title, meta('og:title'), meta('twitter:title')].map(key),
        descriptions: [meta('og:description'), meta('description')].map(key),
      }, key, batch);
      if (declared) add(declared.title, 'inline-data', declared.rank);
      add(caption, 'figure', 74);
      add(articleTitle?.innerText, 'heading', 69);
      for (const h of nearest.filter(x => x.heading).slice(0, 8)) {
        if (h.node === articleTitle) continue;
        add(h.text, 'heading', 67 + (h.node.matches('h1') ? 4 : 0) -
          h.depth * 3 - Math.min(14, Math.floor(h.distance / 50)));
      }
      add(v?.getAttribute('title'), 'element', 46);
      // An accessibility name on a bare player is evidence, not a content title.
      add(labelled, 'element', 39);
      add(v?.getAttribute('aria-label'), 'element', 26);
      if (single) {
        const topLevel = window === window.top;
        add(meta('og:title'), 'page', topLevel ? 55 : 38, true);
        add(meta('twitter:title'), 'page', topLevel ? 53 : 37, true);
        add(document.title, 'page', topLevel ? 43 : 34, true);
      }
    }
    const ranked = candidates.map(candidate => {
      const supporting = new Set(candidates.filter(other =>
        other.family !== candidate.family && other.rank >= 46 &&
        other.normalized === candidate.normalized)
        .map(other => other.family));
      return {...candidate, rank: candidate.rank + Math.min(12, supporting.size * 6)};
    });
    ranked.sort((a, b) => b.rank - a.rank);
    const winner = ranked.find(x => x.rank >= 46);
    const title = winner?.title;
    const heading = clean(articleTitle?.innerText) || nearest.find(x => x.heading)?.text;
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
      || (single ? meta('og:image') : '');
    return {title, titleRank: winner?.rank, context, thumbnail: urlFor(thumb)?.href, width: v?.videoWidth, height: v?.videoHeight,
      durationMs: Number.isFinite(v?.duration) ? Math.round(v.duration * 1000) : null};
  };
  const safeVideoDetails = (element, batch, source) => { try { return videoDetails(element, batch, source); } catch (_) { return null; } };
  window.__p4playerReadVideoDetails = (ids, sources) => {
    const cache = new Map();
    const batch = {};
    return ids.slice(0, 100).map((id, index) => {
      const source = Array.isArray(sources) ? sources[index] : null;
      const cacheKey = JSON.stringify([id, source]);
      if (!cache.has(cacheKey)) {
        const element = anchors.get(id);
        cache.set(cacheKey, element?.isConnected ? safeVideoDetails(element, batch, source) : null);
      }
      return cache.get(cacheKey);
    });
  };
''';
