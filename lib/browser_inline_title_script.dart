const browserInlineTitleScript = r'''
  // Read declarative data only: neither page variables nor JS expressions
  // execute here. Scan a bounded number of small inline scripts per batch.
  const inlineTitleRecords = () => {
    const records = [];
    const scripts = document.querySelectorAll('script:not([src]):not([type="application/ld+json"])');
    for (const script of Array.prototype.slice.call(scripts, 0, 40)) {
      const raw = script.textContent;
      if (!raw || raw.length > 24000) continue;
      const text = raw.trim();
      const literal = /^[{[]/.test(text) ? text :
        text.match(/^(?:(?:const|let|var)\s+)?[$\w]+(?:\.[$\w]+){0,4}\s*=\s*([\s\S]*?)\s*;?$/)?.[1];
      if (!literal) continue;
      let root;
      try { root = JSON.parse(literal); } catch (_) { continue; }
      const queue = [[root, 0]];
      for (let i = 0; i < queue.length && i < 48; i++) {
        const [record, depth] = queue[i];
        if (!record || typeof record !== 'object') continue;
        const entries = Object.entries(record).slice(0, 32);
        if (depth < 4) {
          for (const [, value] of entries) {
            if (value && typeof value === 'object') queue.push([value, depth + 1]);
          }
        }
        if (Array.isArray(record)) continue;
        const links = [];
        const titles = [];
        const addTitle = (field, value) => {
          if (typeof value === 'string' && value.length <= 240 &&
              /(?:^|[_-])(?:name|title|headline)$|(?:Name|Title|Headline)$/.test(field)) titles.push(value);
        };
        for (const [field, value] of entries) {
          if (typeof value === 'string' &&
              /^(?:src|url|href|link|permalink|(?:page|media|video|content|embed)[_-]?url)$/i.test(field)) {
            const url = urlFor(value);
            if (url) links.push(url.href);
          }
          addTitle(field, value);
          // A record may keep descriptive metadata in a neighboring object.
          // Do not inherit titles from lists of related entries or episodes.
          if (value && typeof value === 'object' && !Array.isArray(value)) {
            for (const [nestedField, nestedValue] of Object.entries(value).slice(0, 20)) {
              addTitle(nestedField, nestedValue);
            }
          }
        }
        if (links.length && titles.length) records.push({script, links, titles});
      }
    }
    return records;
  };

  const inlineVideoTitle = (element, mediaUrls, hasOneMedia, textKeys, key, batch) => {
    const pageUrl = urlFor(location.href)?.href;
    const match = (text, name) => text === name || (name.length >= 4 && text.includes(name));
    const localScopes = new Map();
    let best = null;
    for (const {script, links, titles} of (batch.inlineTitleRecords ??= inlineTitleRecords())) {
      const mediaMatch = links.some(url => mediaUrls.has(url));
      const scope = script.parentElement;
      if (!mediaMatch) {
        if (!pageUrl || !links.includes(pageUrl) || !scope || scope === document.body ||
            scope === document.head || !scope.contains(element)) continue;
        if (!localScopes.has(scope)) localScopes.set(scope, hasOneMedia(scope));
        if (!localScopes.get(scope)) continue;
      }
      for (const title of titles) {
        const name = key(title);
        if (!name) continue;
        const inTitle = textKeys.titles.some(text => match(text, name));
        const inDescription = textKeys.descriptions.some(text => match(text, name));
        // Anonymous data is only a title source when publisher text agrees.
        // With only a page match, require both publisher fields as witnesses.
        if (mediaMatch ? !(inTitle || inDescription) : !(inTitle && inDescription)) continue;
        const rank = mediaMatch ? 79 : 64;
        if (!best || rank > best.rank || (rank === best.rank && name.length > best.length)) {
          best = {title, rank, length: name.length};
        }
      }
    }
    return best;
  };
''';
