import 'dart:convert';

import 'browser_dash_projection_script.dart';
import 'browser_manifest_probe_script.dart';
import 'browser_segmented_dash.dart';
import 'browser_mp4_probe_script.dart';
import 'browser_history.dart';
import 'browser_inline_title_script.dart';
import 'browser_video_buttons_script.dart';
import 'browser_video_details_script.dart';
import 'browser_media_takeover_script.dart';
import 'browser_shadow_media_script.dart';
import 'web_video_resolver.dart';

const browserVideoHandler = 'p4playerVideo';

/// Match the browser's default strict-origin-when-cross-origin policy.
String? browserMediaReferer(Uri? document, Uri media) {
  if (document == null ||
      !const {'http', 'https'}.contains(document.scheme) ||
      !const {'http', 'https'}.contains(media.scheme) ||
      !document.hasAuthority ||
      document.userInfo.isNotEmpty ||
      (document.scheme == 'https' && media.scheme == 'http')) {
    return null;
  }
  if (document.origin == media.origin) {
    return document.removeFragment().toString();
  }
  return '${document.origin}/';
}

const browserVideoScript =
    r'''
(() => {
  if (window.__p4playerVideoInstalled) {
    window.dispatchEvent(new Event('p4playerRescanVideo'));
    return;
  }
  window.__p4playerVideoInstalled = true;

  const extension = /\.(?:m3u8|mpd|mp4|m4v|webm|mov|mkv|ogv)$/i;
  const manifest = /\.(?:m3u8|mpd)$/i;
  const mediaType = /^(?:video\/|application\/(?:vnd\.apple\.mpegurl|x-mpegurl|dash\+xml))/i;
  const all = new Map(), playlists = new Map(), anchors = new Map();
  const ids = new WeakMap(), scannedScripts = new WeakSet(), encryptedVideos = new WeakSet();
  const configuredSources = [], protectedScopes = new Set();
  const protectedArea = (element) => [...protectedScopes].some((owner) => within(owner, element)) ||
    (protectedScopes.has(null) && mediaQuery(document, 'video,iframe').length === 1);
  const protectedVideo = (video) => !!video.mediaKeys || encryptedVideos.has(video) || protectedArea(video);
  const frameTag = 'p4player-inline-media';
  const validAnchor = (id) => typeof id === 'string' && /^media-\d{1,6}$/.test(id);
  let nextId = 0, nextGroup = 0, timer, lastReport = '', lastOffer = 0;
  let activeVideo = null, activeUntil = 0, discoveryRetries = [];
  let mounted = null, observer = null, raf = 0;
  let page = location.href, routeBegan = 0;

  const syncRoute = () => {
    if (page === location.href) return;
    page = location.href;
    routeBegan = performance.now();
    all.clear();
    playlists.clear();
    configuredSources.length = 0;
    stopDiscoveryRetries();
    protectedScopes.clear();
    probeResources.clear();
    verifiedBlobs.clear();
    hlsChildren.clear();
    activeVideo = null;
    activeUntil = 0;
    lastReport = '';
    lastOffer = 0;
  };

  const browserUserAgent = navigator.userAgent;
  const bridge = (payload) => {
    if (window !== window.top) {
      if (payload.kind !== 'layout') window.parent.postMessage({[frameTag]: payload}, '*');
      return Promise.resolve(false);
    }
    const send = window.flutter_inappwebview?.callHandler;
    return send ? send.call(window.flutter_inappwebview, 'p4playerVideo', {...payload, page, userAgent: browserUserAgent}) : null;
  };
  const safely = (result) => { if (result) Promise.resolve(result).catch(() => {}); };

  const urlFor = (value) => {
    if (!value || typeof value !== 'string' || value.length > 8192) return null;
    try {
      const u = new URL(value, document.baseURI);
      if (!['http:', 'https:'].includes(u.protocol) || u.username || u.password) return null;
      u.hash = '';
      return u;
    } catch (_) {
      return null;
    }
  };

  const anchorFor = (element) => {
    if (!element) return '';
    if (!ids.has(element)) {
      ids.set(element, 'media-' + (++nextId));
    }
    const id = ids.get(element);
    anchors.set(id, element);
    return id;
  };

  const remember = (value, title = '', type = '', declared = false, element, priority = 0,
    sourceDocument = location.href, renditionGroup = '') => {
    syncRoute();
    const uri = urlFor(value);
    if (!uri || (!declared && !extension.test(uri.pathname) && !mediaType.test(type))) return null;
    const key = uri.href;
    let entry = all.get(key);
    if (!entry) {
      if (all.size >= 64) return null;
      entry = {url: key, title: '', anchor: '', priority: -1, document: ''};
      all.set(key, entry);
    }
    if (!entry.title && typeof title === 'string') entry.title = title.slice(0, 200);
    if (renditionGroup && !entry.renditionGroup) entry.renditionGroup = renditionGroup;
    if (element && priority >= entry.priority) {
      entry.anchor = anchorFor(element);
      entry.priority = priority;
      entry.document = urlFor(sourceDocument)?.href || '';
    } else if (!entry.document) {
      entry.document = urlFor(sourceDocument)?.href || '';
    }
    if (manifest.test(uri.pathname) || /mpegurl|dash\+xml/i.test(type)) {
      playlists.set(key, entry);
    }
    return entry;
  };

  const hasMediaSource = (video) => !!(video.currentSrc || video.srcObject ||
    video.getAttribute('src') || video.querySelector('source[src]'));

  const hasMediaSourceOrFrame = (element) => element.matches('iframe') || hasMediaSource(element);

  const fromVideo = (video) => {
    if (protectedVideo(video)) return [];
    const title = video.getAttribute('title') || video.getAttribute('aria-label') || '';
    const result = new Map();
    const add = (url, type) => {
      const item = remember(url, title, type || '', true, video, 3);
      if (item) result.set(item.url, item);
    };
    add(video.currentSrc);
    add(video.getAttribute('src'));
    for (const source of video.querySelectorAll('source[src]')) {
      add(source.getAttribute('src'), source.getAttribute('type'));
    }
    return [...result.values()];
  };

  const usable = (element, manual = false) => {
    if (!element?.isConnected) return false;
    const size = element.getBoundingClientRect();
    return size.width >= (manual ? 48 : 120) && size.height >= (manual ? 32 : 70);
  };

  const scopeFor = (script) => {
    for (let element = script.parentElement; element && element !== document.body &&
         element !== document.head; element = element.parentElement) {
      const embedded = mediaQuery(element, 'video, iframe[src]').find((item) =>
        usable(item) && (item.matches('video') || urlFor(item.getAttribute('src'))));
      if (embedded) return embedded;
      if (usable(element)) return element;
    }
    return null;
  };

  const decodeSource = (value) => {
    let decoded = value.replace(/\\\//g, '/').replace(/\\u([0-9a-f]{4})/gi,
      (_, hex) => String.fromCharCode(parseInt(hex, 16)));
    if (!/^(?:https?:)?\/\//i.test(decoded) && /%2f|%3a/i.test(decoded)) {
      try { decoded = decodeURIComponent(decoded); } catch (_) {}
    }
    return decoded;
  };

  const scanScripts = () => {
    for (const script of mediaQuery(document, 'script:not([src])')) {
      if (scannedScripts.has(script)) continue;
      const code = script.textContent || '';
      if (code.length) scannedScripts.add(script);
      if (code.length > 524288) continue;
      const protectedConfig = /(?:video|player|playback|sources)/i.test(code) &&
        /(?:^|[\s,{])["']?drm["']?\s*:\s*(?:true\b|["']true["'])/i.test(code);
      const hasMedia = /(?:m3u8|mpd|mp4|webm|m4v|mov|mkv|ogv)/i.test(code);
      if (!protectedConfig && !hasMedia) continue;
      const element = scopeFor(script);
      if (protectedConfig) protectedScopes.add(element);
      if (!hasMedia) continue;
      const sourceArrays = /(?:^|[\s,{])["']?sources["']?\s*:\s*\[([\s\S]{1,12288}?)\]/gi;
      for (const group of code.matchAll(sourceArrays)) {
        const urls = [];
        const fields = /(?:^|[\s,{])["']?(?:src|file|url)["']?\s*:\s*["']([^"'\s]+)["']/gi;
        const entries = [...group[1].matchAll(fields)];
        let preferred = '';
        for (const [index, field] of entries.entries()) {
          const uri = urlFor(decodeSource(field[1]));
          if (!uri || !extension.test(uri.pathname) || urls.includes(uri.href)) continue;
          urls.push(uri.href);
          const record = group[1].slice(field.index, entries[index + 1]?.index ?? group[1].length);
          if (/["']?default["']?\s*:\s*(?:true\b|["']true["'])/i.test(record)) preferred = uri.href;
        }
        if (urls.length > 1 && configuredSources.length < 32) {
          const name = 'r' + (++nextGroup);
          const remaining = urls.filter((url) => url !== preferred);
          const progressive = remaining.find((url) => !manifest.test(urlFor(url).pathname));
          const adaptive = remaining.find((url) => manifest.test(urlFor(url).pathname));
          const sources = [...new Set([preferred, progressive, adaptive, ...remaining].filter(Boolean))].slice(0, 12);
          configuredSources.push({owner: element, urls: sources});
          for (const source of sources) remember(source, '', '', false, element, 1, location.href, name);
        }
      }
      const quoted = /"([^"\\]*(?:\\.[^"\\]*)*)"|'([^'\\]*(?:\\.[^'\\]*)*)'/g;
      for (const match of code.matchAll(quoted)) {
        const raw = match[1] ?? match[2];
        if (raw.length > 8192 || /\s/.test(raw)) continue;
        const before = code.slice(Math.max(0, match.index - 44), match.index);
        if (/(?:next|prev|previous)[\w-]*["']?\s*:\s*$/i.test(before) ||
            /\b(?:url|src|file)[_-](?:next|prev)\s*["']?\s*:\s*$/i.test(before)) continue;
        remember(decodeSource(raw), '', '', false, element, 1);
      }
    }
  };

  const scan = () => {
    syncRoute();
    const direct = new Set();
    for (const [root, observer] of openMediaRoots) {
      if (!root.host.isConnected) {
        observer.disconnect();
        openMediaRoots.delete(root);
      }
    }
    const videos = mediaQuery(document, 'video');
    scanScripts();
    const sourcedRoots = new Set(videos.filter(hasMediaSource).map((video) => video.getRootNode()));
    updateVideoButtons(videos.filter((video) => {
      const root = video.getRootNode();
      return root === document || hasMediaSource(video) || !sourcedRoots.has(root);
    }));
    for (const [url, item] of all) {
      const stale = !observedSourceCurrent(url);
      if (stale) verifiedBlobs.delete(url);
      if ((stale && item.priority < 3) || hlsLeaf(item)) {
        all.delete(url);
        playlists.delete(url);
      }
    }
    probeOpaqueMedia(videos);
    for (const video of videos) {
      for (const item of fromVideo(video)) direct.add(item.url);
    }
    const visible = videos.filter((video) => usable(video, true));
    for (const group of configuredSources) {
      const related = group.owner ? visible.filter((video) => within(group.owner, video)) :
        configuredSources.length === 1 ? visible : [];
      if (related.length !== 1 || protectedVideo(related[0])) continue;
      for (const url of group.urls) {
        const item = all.get(url);
        if (item && item.priority < 2) {
          item.anchor = anchorFor(related[0]);
          item.priority = 1;
        }
      }
    }
    for (const [url, item] of all) {
      if ((item.priority === 3 && !direct.has(url)) ||
          (item.anchor && !anchors.get(item.anchor)?.isConnected)) {
        all.delete(url);
        playlists.delete(url);
      }
    }
    const items = [...all.values()].filter((item) => {
      const owner = anchors.get(item.anchor);
      if (owner) return !protectedArea(owner) && !(owner.matches('video') && protectedVideo(owner));
      return visible.length !== 1 || !protectedVideo(visible[0]);
    });
    const signature = JSON.stringify(items);
    if (activeVideo && !activeVideo.paused && Date.now() < activeUntil) offerActive();
    if (signature === lastReport) return;
    const sent = bridge({kind: 'report', items});
    if (sent) {
      lastReport = signature;
      Promise.resolve(sent).catch(() => { lastReport = ''; });
    }
  };

  const schedule = () => {
    if (timer) return;
    timer = setTimeout(() => {
      timer = null;
      scan();
    }, 180);
  };

  const renditionKey = (value) => {
    const uri = urlFor(value);
    if (!uri) return '';
    const parts = uri.pathname.toLowerCase().split('/').filter(Boolean);
    let stem = (parts.pop() || '').replace(/\.[a-z0-9]+$/, '');
    if (/^(?:index|master|playlist|manifest|stream|prog_index)$/.test(stem)) stem = parts.pop() || '';
    stem = stem.replace(/(?:[-_.](?:lo|low|hi|high|hd|sd|uhd|[0-9]{3,4}p))+$/, '');
    return stem.length >= 8 && !/^(?:mainvideo|sourcevideo|videoplayback|mediafile)$/.test(stem) ?
      uri.origin + '/' + stem : '';
  };

  const candidatesFor = (video, manual = false) => {
    if (protectedVideo(video)) return [];
    const anchor = anchorFor(video);
    const direct = fromVideo(video);
    const current = urlFor(video.currentSrc)?.href;
    const keys = new Set(direct.map((item) => renditionKey(item.url)).filter(Boolean));
    const scopedGroups = configuredSources.filter((group) =>
      within(group.owner, video) && mediaQuery(group.owner, 'video,iframe').filter(hasMediaSourceOrFrame).length <= 1);
    const singleVideo = [...videoButtons.keys()].filter((item) => usable(item, true)).length === 1;
    const relatedGroups = scopedGroups.length ? scopedGroups :
      singleVideo && configuredSources.length === 1 ? configuredSources : [];
    const activeGroup = configuredSources.find((group) =>
      group.urls.some((url) => direct.some((item) => item.url === url) || keys.has(renditionKey(url))));
    // An unmatched current source while a unique main source list exists can
    // be a preroll. Don't auto-take it; the manual button selects the list.
    if (!manual && current && !activeGroup && relatedGroups.length === 1) return [];
    const group = activeGroup ?? (manual && relatedGroups.length === 1 ? relatedGroups[0] : null);
    if (group && !activeGroup) {
      return group.urls.map((url) => all.get(url)).filter(Boolean)
        .slice(0, 3).map((item) => ({...item, anchor}));
    }
    const matches = [...all.values()].filter((item) => {
      const owner = anchors.get(item.anchor);
      if (!observedSourceCurrent(item.url) || hlsLeaf(item)) return false;
      return owner === video || (!owner && keys.has(renditionKey(item.url))) ||
        (item.priority >= 1 && within(owner, video) && mediaQuery(owner, 'video,iframe').filter(hasMediaSourceOrFrame).length === 1);
    });
    const unique = new Map();
    for (const item of [direct.find((item) => item.url === current), ...direct,
      ...(group?.urls.map((url) => all.get(url)) ?? []),
      ...matches.sort((a, b) => Number(playlists.has(b.url)) - Number(playlists.has(a.url)))]) {
      if (item && !unique.has(item.url)) unique.set(item.url, {...item, anchor});
    }
    if (!unique.size && [...videoButtons.keys()].filter((item) => usable(item, true)).length === 1) {
      const unbound = [...playlists.values()].filter((item) => !item.anchor);
      if (unbound.length === 1) unique.set(unbound[0].url, {...unbound[0], anchor});
    }
    return [...unique.values()].slice(0, 3);
  };

  const offerActive = () => {
    if (!activeVideo?.isConnected || Date.now() - lastOffer < 450) return;
    const candidates = candidatesFor(activeVideo);
    if (window === window.top && !candidates.length) return;
    lastOffer = Date.now();
    safely(bridge({kind: 'offer', items: candidates}));
  };

  let backgrounded = false;
  const stopDiscoveryRetries = () => {
    for (const retry of discoveryRetries) clearTimeout(retry);
    discoveryRetries = [];
  };
  const played = (event) => {
    syncRoute();
    const video = event.target;
    if (!(video instanceof HTMLMediaElement)) return;
    if (backgrounded) {
      if (!video.paused) video.pause();
      return;
    }
    if (suppress(video) || suppressReplacement(video) ||
        !(video instanceof HTMLVideoElement) || protectedVideo(video)) return;
    if (!event.isTrusted || video.ended || !usable(video)) return;
    const fresh = activeVideo !== video || Date.now() >= activeUntil;
    activeVideo = video;
    activeUntil = Date.now() + 8000;
    offerActive();
    schedule();
    if (!fresh) return;
    stopDiscoveryRetries();
    discoveryRetries = [600, 1600, 3600].map((delay) => setTimeout(() => {
      if (activeVideo === video && !video.paused && !backgrounded && !mounted) schedule();
    }, delay));
  };
  const layout = () => {
    if (!mounted?.element.isConnected) return null;
    const box = mounted.element.getBoundingClientRect(), view = window.visualViewport;
    if (box.width <= 0 || box.height <= 0) return null;
    return {x: box.left - (view?.offsetLeft || 0), y: box.top - (view?.offsetTop || 0),
      width: box.width, height: box.height,
      viewportWidth: view?.width || window.innerWidth, viewportHeight: view?.height || window.innerHeight};
  };

  const scheduleLayout = () => {
    if ((!mounted && !mediaLock?.target) || raf) return;
    raf = requestAnimationFrame(() => {
      raf = 0;
      recoverMounted();
      if (!mounted) return;
      const bounds = layout();
      const previous = mounted.bounds;
      if (bounds === previous ||
          (bounds && previous && Object.keys(bounds).every((key) => bounds[key] === previous[key]))) return;
      mounted.bounds = bounds;
      safely(bridge({kind: 'layout', anchor: mounted.id, token: mounted.token, bounds}));
    });
  };

  const setForeground = (visible) => {
    backgrounded = !visible;
    scheduleVideoButtonLayout();
    if (backgrounded) {
      for (const media of mediaQuery(document, 'video, audio')) media.pause();
    }
    for (let i = 0; i < window.frames.length; i++) {
      window.frames[i].postMessage({[frameTag]: {kind: 'visibility', visible}}, '*');
    }
  };

''' +
    browserShadowMediaScript +
    browserMp4ProbeScript +
    browserManifestProbeScript +
    browserDashProjectionScript +
    browserInlineTitleScript +
    browserVideoDetailsScript +
    browserMediaTakeoverScript +
    browserVideoButtonsScript +
    r'''  const bindMediaEvents = (root) => {
    root.addEventListener('play', played, true);
    root.addEventListener('playing', played, true);
    root.addEventListener('encrypted', (event) => {
      if (!(event.target instanceof HTMLVideoElement) || !event.isTrusted) return;
      encryptedVideos.add(event.target);
      if (within(mediaLock?.root, event.target) ||
          mediaLock?.extra.has(event.target) ||
          matchesLockedSource(event.target, mediaLock?.source)) loseLock(mediaLock);
      schedule();
    }, true);
    root.addEventListener('volumechange', (event) => {
      if (event.target instanceof HTMLMediaElement) suppress(event.target);
    }, true);
    root.addEventListener('loadedmetadata', schedule, true);
    root.addEventListener('emptied', schedule, true);
  };
  bindMediaEvents(document);
  window.addEventListener('flutterInAppWebViewPlatformReady', schedule);
  window.addEventListener('p4playerPageVisibility-false', () => setForeground(false));
  window.addEventListener('p4playerPageVisibility-true', () => setForeground(true));
  const rescan = () => { lastReport = ''; schedule(); };
  const routeChanged = () => { syncRoute(); schedule(); };
  window.navigation?.addEventListener('currententrychange', routeChanged);
  window.addEventListener('popstate', routeChanged);
  window.addEventListener('hashchange', routeChanged);
  window.addEventListener('pageshow', rescan);
  window.addEventListener('p4playerRescanVideo', rescan);
  window.addEventListener('scroll', scheduleLayout, {capture: true, passive: true});
  window.addEventListener('resize', scheduleLayout);
  window.visualViewport?.addEventListener('scroll', scheduleLayout);
  window.visualViewport?.addEventListener('resize', scheduleLayout);

  window.addEventListener('message', (event) => {
    const message = event.data?.[frameTag];
    if (!message || takeoverMessage(event, message)) return;
    if (message.kind === 'visibility' && event.source === window.parent && event.source !== window) {
      setForeground(message.visible === true);
      return;
    }
    if (!['report', 'offer', 'activate'].includes(message.kind) || !Array.isArray(message.items)) return;
    const iframe = mediaQuery(document, 'iframe').find((item) => item.contentWindow === event.source);
    if (!iframe || protectedArea(iframe)) return;
    if (message.kind === 'report') {
      const urls = new Set(message.items.slice(0, 64).map((item) => urlFor(item?.url)?.href));
      for (const [url, item] of all) {
        if (item.priority === 2 && anchors.get(item.anchor) === iframe && !urls.has(url)) {
          all.delete(url);
          playlists.delete(url);
        }
      }
    }
    const items = message.items.slice(0, 64).map((item) => {
      if (!item) return null;
      const documentURL = urlFor(item.document);
      const verifiedDocument = documentURL?.origin === event.origin ? documentURL.href :
        (urlFor(iframe.getAttribute('src'))?.origin === event.origin ? iframe.src : event.origin);
      const group = typeof item.renditionGroup === 'string' &&
        /^r\d{1,6}(?:-\d{1,6}){0,8}$/.test(item.renditionGroup)
        ? item.renditionGroup + '-' + anchorFor(iframe).slice(6) : '';
      const entry = remember(item.url, item.title, '', true, iframe, 2, verifiedDocument, group);
      if (entry && item.dashTracks) entry.dashTracks = item.dashTracks;
      if (entry && item.projectedDash) entry.projectedDash = item.projectedDash;
      if (entry && ['hls', 'fmp4'].includes(item.format)) entry.format = item.format;
      if (entry && item.hlsVariant) entry.hlsVariant = item.hlsVariant;
      return entry;
    }).filter(Boolean);
    schedule();
    if (message.kind === 'activate') {
      if (!Array.isArray(message.framePath) || !message.framePath.length ||
          message.framePath.length > 8 || !message.framePath.every(validAnchor)) return;
      const anchor = anchorFor(iframe);
      const candidates = message.protected ? [] : items.length ? items :
        [...playlists.values()].filter((item) => within(anchors.get(item.anchor), iframe));
      const framePath = window === window.top ? message.framePath : [anchor, ...message.framePath];
      safely(bridge({kind: 'activate', items: candidates.map((item) => ({...item, anchor})),
        framePath, protected: message.protected === true}));
    } else if (message.kind === 'offer' && !mounted) {
      const known = [...playlists.values()].filter((item) => {
        const owner = anchors.get(item.anchor);
        if (owner === iframe || within(owner, iframe)) return true;
        // Some players replace a placeholder iframe with an equally sized
        // cross-origin iframe. The actual play event identifies the new frame.
        if (!usable(owner)) return false;
        const a = owner.getBoundingClientRect(), b = iframe.getBoundingClientRect();
        return Math.abs(a.left - b.left) < 8 && Math.abs(a.top - b.top) < 8 &&
          Math.abs(a.right - b.right) < 8 && Math.abs(a.bottom - b.bottom) < 8;
      });
      const candidates = items.length ? items : known.map((item) => ({...item, anchor: anchorFor(iframe)}));
      if (candidates.length) safely(bridge({kind: 'offer', items: candidates}));
      else if (window !== window.top) safely(bridge({kind: 'offer', items: []}));
    }
  });

  const mediaTreeChanged = (nodes, selector) => {
    for (const node of nodes) {
      if (node.nodeType === 1 && (node.matches(selector) || node.querySelector(selector))) return true;
    }
    return false;
  };
  const observeMediaChanges = (records) => {
    let layoutChanged = false, discoveryChanged = false;
    for (const record of records) {
      if (record.type === 'attributes') {
        if (videoButtonHosts.has(record.target)) continue;
        layoutChanged = true;
        if (record.attributeName === 'src' && record.target.matches('video,source,script,iframe')) {
          discoveryChanged = true;
        }
      } else {
        for (const node of record.addedNodes) {
          if (node.shadowRoot) observeMediaRoot(node.shadowRoot);
        }
        for (const nodes of [record.addedNodes, record.removedNodes]) {
          if (!layoutChanged) {
            for (const node of nodes) {
              if (!videoButtonHosts.has(node)) { layoutChanged = true; break; }
            }
          }
          if (!discoveryChanged && mediaTreeChanged(nodes, 'video,source,script,iframe')) discoveryChanged = true;
        }
      }
      if (layoutChanged && discoveryChanged) break;
    }
    if (layoutChanged) {
      scheduleLayout();
      scheduleVideoButtonLayout();
    }
    if (discoveryChanged) {
      scheduleLayout();
      schedule();
    }
  };
  const mediaMutationOptions = {
    subtree: true, childList: true, attributes: true, attributeFilter: ['src', 'hidden', 'style', 'class'],
  };
  new MutationObserver(observeMediaChanges).observe(document, mediaMutationOptions);
  installOpenMediaRoots();
  installManifestResponseObserver();

  try {
    new PerformanceObserver((list) => {
      syncRoute();
      let found = false, videos;
      const bySource = new Map();
      for (const entry of list.getEntries()) {
        if (entry.startTime < routeBegan) continue;
        const type = entry.contentType || '';
        const kind = resourceKind(entry.name, type);
        if (kind && fetchRequest(entry.initiatorType)) {
          if (rememberProbeResource(entry, kind)) found = true;
          // Page Fetch/XHR responses are not necessarily standalone media.
          continue;
        }
        if (entry.initiatorType !== 'video' && !/mpegurl|dash\+xml/i.test(type) &&
            !/\.(?:m3u8|mpd)(?:[?#]|$)/i.test(entry.name)) continue;
        const uri = urlFor(entry.name);
        if (!uri) continue;
        if (!videos) {
          videos = mediaQuery(document, 'video').filter((video) => usable(video));
          for (const video of videos) {
            const source = urlFor(video.currentSrc)?.href;
            if (source && !bySource.has(source)) bySource.set(source, video);
          }
        }
        const element = bySource.get(uri.href) || (videos.length === 1 ? videos[0] : null);
        if (remember(uri.href, '', type, false, element, 0)) found = true;
      }
      if (found) schedule();
    }).observe({type: 'resource', buffered: true});
  } catch (_) {}

  schedule();
})();
''';

class BrowserVideoBounds {
  const BrowserVideoBounds({
    required this.x,
    required this.y,
    required this.width,
    required this.height,
    required this.viewportWidth,
    required this.viewportHeight,
  });

  final double x, y, width, height, viewportWidth, viewportHeight;

  @override
  bool operator ==(Object other) =>
      other is BrowserVideoBounds &&
      x == other.x &&
      y == other.y &&
      width == other.width &&
      height == other.height &&
      viewportWidth == other.viewportWidth &&
      viewportHeight == other.viewportHeight;

  @override
  int get hashCode =>
      Object.hash(x, y, width, height, viewportWidth, viewportHeight);

  static BrowserVideoBounds? decode(Object? input) {
    var value = input;
    if (value is String) {
      try {
        value = jsonDecode(value);
      } on FormatException {
        return null;
      }
    }
    if (value is! Map) return null;
    final fields = [
      for (final key in [
        'x',
        'y',
        'width',
        'height',
        'viewportWidth',
        'viewportHeight',
      ])
        value[key],
    ];
    if (fields.any(
      (value) => value is! num || !value.isFinite || value.abs() > 1000000,
    )) {
      return null;
    }
    final values = fields.cast<num>().map((value) => value.toDouble()).toList();
    if (values.skip(2).any((value) => value <= 0)) return null;
    return BrowserVideoBounds(
      x: values[0],
      y: values[1],
      width: values[2],
      height: values[3],
      viewportWidth: values[4],
      viewportHeight: values[5],
    );
  }
}

class BrowserVideoMessage {
  const BrowserVideoMessage({
    required this.offer,
    required this.videos,
    this.framePath,
    this.isProtected = false,
  });

  final bool offer, isProtected;
  final List<WebVideo> videos;
  final List<String>? framePath;
  bool get isActivation => framePath != null;

  static final _anchor = RegExp(r'^media-\d{1,6}$');
  static final _group = RegExp(r'^r\d{1,6}(?:-\d{1,6}){0,8}$');

  static BrowserVideoMessage? decode(List<dynamic> args, Uri page) {
    final payload = args.firstOrNull;
    if (payload is! Map || payload['items'] is! List) return null;
    final kind = payload['kind'];
    if (kind != 'offer' && kind != 'report' && kind != 'activate') return null;
    final path = payload['framePath'];
    if (kind == 'activate' &&
        (path is! List ||
            path.length > 8 ||
            !path.every((id) => id is String && _anchor.hasMatch(id)))) {
      return null;
    }
    final rawAgent = payload['userAgent'];
    final userAgent =
        rawAgent is String &&
            rawAgent.isNotEmpty &&
            rawAgent.length <= 512 &&
            rawAgent.codeUnits.every((code) => code >= 32 && code <= 126)
        ? rawAgent
        : null;
    final found = <Uri, WebVideo>{};
    for (final item in (payload['items'] as List).take(64)) {
      if (item is! Map || item['url'] is! String) continue;
      final uri = browserAddress(item['url'] as String)?.removeFragment();
      if (uri == null) continue;
      final title = item['title'];
      final anchor = item['anchor'];
      final group = item['renditionGroup'];
      final format = const {'hls', 'fmp4'}.contains(item['format'])
          ? item['format'] as String
          : null;
      final rawVariant = item['hlsVariant'];
      final variant =
          format == 'hls' && rawVariant is String && rawVariant.length <= 8192
          ? browserAddress(rawVariant)
          : null;
      found.putIfAbsent(
        uri,
        () => WebVideo(
          uri,
          page: page,
          userAgent: userAgent,
          format: format,
          hlsVariant:
              variant != null &&
                  variant.scheme == 'https' &&
                  variant.origin == uri.origin &&
                  !variant.hasFragment &&
                  variant != uri
              ? variant
              : null,
          dashTracks: BrowserDashTracks.decode(item['dashTracks'], uri),
          projectedDash: BrowserSegmentedDash.decode(
            item['projectedDash'],
            uri,
          ),
          renditionGroup: group is String && _group.hasMatch(group)
              ? group
              : null,
          document: item['document'] is String
              ? browserAddress(item['document'] as String)?.removeFragment()
              : null,
          title: title is String && title.isNotEmpty && title.length <= 200
              ? title
              : null,
          anchor: anchor is String && _anchor.hasMatch(anchor) ? anchor : null,
        ),
      );
    }
    return BrowserVideoMessage(
      offer: kind == 'offer',
      isProtected: kind == 'activate' && payload['protected'] == true,
      framePath: kind == 'activate' ? List<String>.from(path as List) : null,
      videos: found.values.toList(growable: false),
    );
  }
}
