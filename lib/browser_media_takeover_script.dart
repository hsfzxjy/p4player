const browserMediaTakeoverScript = r'''

  // Use the outermost single-media wrapper matching the actual video footprint.
  // This removes the site's chrome without swallowing nearby episode lists.
  const playerSurface = (element) => {
    const box = element.getBoundingClientRect();
    let root = element;
    for (let i = 0; i < 4; i++) {
      const parent = root.parentElement || root.getRootNode()?.host;
      if (!parent || parent === document.body || parent === document.documentElement) break;
      const b = parent.getBoundingClientRect();
      const slack = 24;
      if (Math.abs(b.left - box.left) > slack || Math.abs(b.top - box.top) > slack ||
          Math.abs(b.right - box.right) > slack || Math.abs(b.bottom - box.bottom) > slack ||
          mediaQuery(parent, 'video,iframe').filter(hasMediaSourceOrFrame).length > 1) break;
      root = parent;
    }
    return root;
  };

  let mediaLock = null;
  const pendingLocks = new Map();
  const domMedia = (root) => [
    ...(root.matches?.('video,audio') ? [root] : []),
    ...mediaQuery(root, 'video,audio'),
  ];
  const domFrames = (root, manual = false) => [
    ...(root.matches?.('iframe') ? [root] : []),
    ...mediaQuery(root, 'iframe'),
  ].filter((frame) => frame.contentWindow && usable(frame, manual));

  const post = (target, kind, token, extra = {}) =>
    target.postMessage({[frameTag]: {kind, token, ...extra}}, '*');

  const suppress = (media) => {
    if (!mediaLock || !within(mediaLock.root, media)) return false;
    if (!mediaLock.states.has(media)) {
      mediaLock.states.set(media, {muted: media.muted, resume: !media.paused && !media.ended});
    }
    if (!media.muted) media.muted = true;
    if (!media.paused) media.pause();
    return media.muted && media.paused;
  };

  const releaseMedia = (token, resume = false) => {
    const lock = mediaLock;
    if (!lock || lock.token !== token) return;
    mediaLock = null;
    scheduleVideoButtonLayout();
    lock.observer?.disconnect();
    for (const [frame, onLoad] of lock.frames) {
      frame.removeEventListener('load', onLoad);
      const child = frame.contentWindow;
      if (child) {
        const waiter = pendingLocks.get(child);
        if (waiter?.token === token) waiter.finish({ok: false});
        post(child, 'release', token, {resume});
      }
    }
    for (const [media, state] of lock.states) {
      media.muted = state.muted;
      if (resume && state.resume && media.isConnected) safely(media.play());
    }
  };

  const loseLock = (lock) => {
    if (mediaLock !== lock || lock.lost) return;
    lock.lost = true;
    if (window === window.top) safely(bridge({kind: 'lock-lost', token: lock.token}));
    else post(window.parent, 'lock-lost', lock.token);
  };

  const askFrame = (frame, token, framePath, source) => {
    const child = frame.contentWindow;
    return new Promise((resolve) => {
      const timeout = setTimeout(() => finish({ok: false}), 1400);
      const finish = (ok) => {
        clearTimeout(timeout);
        pendingLocks.delete(child);
        resolve(ok);
      };
      pendingLocks.set(child, {token, finish});
      post(child, 'lock', token, {framePath, source});
    });
  };

  const acquireMedia = async (root, token, framePath = null, source = null) => {
    if (mediaLock) return false;
    const media = domMedia(root);
    if (media.some(protectedVideo)) return false;
    const frames = domFrames(root, framePath !== null);
    if (framePath?.length && frames.length !== 1) return false;
    if (!media.length && !frames.length) return false;
    const start = (media.find((item) => !item.paused && !item.ended) ?? media[0])?.currentTime;
    const lock = mediaLock = {root, token, position: Number.isFinite(start) ? start : 0,
      states: new Map(), frames: new Map(), observer: null};
    const quiet = media.map(suppress).every(Boolean);
    for (const frame of frames) {
      const onLoad = () => loseLock(lock);
      lock.frames.set(frame, onLoad);
      frame.addEventListener('load', onLoad);
    }
    lock.observer = new MutationObserver((records) => {
      if (!records.some(({addedNodes, removedNodes}) =>
          mediaTreeChanged(addedNodes, 'video,audio,iframe') ||
          mediaTreeChanged(removedNodes, 'video,audio,iframe'))) return;
      for (const [item, state] of lock.states) {
        if (!within(root, item)) {
          lock.states.delete(item);
          item.muted = state.muted;
        }
      }
      for (const item of domMedia(root)) {
        if (protectedVideo(item)) { loseLock(lock); return; }
        suppress(item);
      }
      if (domFrames(root, framePath !== null).some((frame) => !lock.frames.has(frame))) loseLock(lock);
    });
    const lockOptions = {childList: true, subtree: true};
    lock.observer.observe(root, lockOptions);
    for (const shadow of openMediaRoots.keys()) {
      if (within(root, shadow.host)) lock.observer.observe(shadow, lockOptions);
    }
    const children = await Promise.all(frames.map((frame) => askFrame(frame, token, framePath, source)));
    lock.childDetails = children.length === 1 && children[0].ok ? children[0].details : null;
    lock.position ||= children.find((child) => Number.isFinite(child.position) && child.position > 0)?.position ?? 0;
    return mediaLock === lock && !lock.lost && quiet && children.every((child) => child.ok === true);
  };

  window.__p4playerUnmount = (token = mounted?.token, resume = false) => {
    if (mounted?.token === token && mounted) {
      const {surface, opacity, priority, inert} = mounted;
      if (opacity) surface.style.setProperty('opacity', opacity, priority);
      else surface.style.removeProperty('opacity');
      surface.inert = inert;
      mounted = null;
      scheduleVideoButtonLayout();
      observer?.disconnect();
      observer = null;
    }
    releaseMedia(token, resume);
  };

  const recoverVideo = (id, source) => {
    const original = anchors.get(id);
    if (original?.isConnected || !source) return original;
    const matches = mediaQuery(document, 'video').filter((video) =>
      usable(video, true) && !protectedVideo(video) && candidatesFor(video, true).some((item) => item.url === source));
    return matches.length === 1 ? matches[0] : original;
  };

  window.__p4playerMount = async (id, token, framePath = null, source = null) => {
    const element = framePath?.length ? anchors.get(id) : recoverVideo(id, source);
    const manual = Array.isArray(framePath);
    if (!usable(element, manual) || protectedArea(element) || mounted || mediaLock ||
        (manual && (framePath.length ? !element.matches('iframe') : !element.matches('video')))) return null;
    const surface = playerSurface(element);
    if (!await acquireMedia(surface, token, framePath, source) || !usable(element, manual)) {
      releaseMedia(token, true);
      return null;
    }
    mounted = {id, token, element, surface, opacity: surface.style.getPropertyValue('opacity'),
      priority: surface.style.getPropertyPriority('opacity'), inert: surface.inert};
    surface.style.setProperty('opacity', '0', 'important');
    surface.inert = true;
    scheduleVideoButtonLayout();
    observer = new ResizeObserver(scheduleLayout);
    observer.observe(element);
    if (document.body) observer.observe(document.body);
    mounted.bounds = layout();
    const outer = safeVideoDetails(element);
    const child = mediaLock.childDetails;
    const details = child ? {...child, title: child.title || outer?.title,
      thumbnail: child.thumbnail || outer?.thumbnail,
      context: [...(Array.isArray(child.context) ? child.context : []), ...(outer?.context || [])].slice(0, 24)} : outer;
    return {...mounted.bounds, position: mediaLock.position, details};
  };

  const takeoverMessage = (event, message) => {
    const {kind, token} = message;
    const parent = event.source === window.parent && window !== window.top;
    if (kind === 'lock' && parent && typeof token === 'string') {
      const path = Array.isArray(message.framePath) ? message.framePath : null;
      const target = path?.length === 1 ? recoverVideo(path[0], message.source) :
        path?.length ? anchors.get(path[0]) : null;
      const root = path === null ? document.documentElement :
        usable(target, true) &&
        (path.length > 1 ? target.matches('iframe') : target.matches('video')) ? playerSurface(target) : null;
      const acquire = root ? acquireMedia(root, token, path?.slice(1) ?? null, message.source) :
        Promise.resolve(false);
      scheduleVideoButtonLayout();
      acquire.then((ok) => {
        if (!ok) releaseMedia(token, true);
        post(event.source, 'locked', token, {ok, position: ok ? mediaLock.position : 0,
          details: ok ? mediaLock.childDetails || safeVideoDetails(target ?? domMedia(root).find(x => x.matches('video'))) : null});
      });
      return true;
    }
    if (kind === 'release' && parent) {
      releaseMedia(token, message.resume === true);
      return true;
    }
    if (kind === 'locked') {
      const waiter = pendingLocks.get(event.source);
      if (waiter?.token === token) waiter.finish(message);
      return true;
    }
    if (kind === 'lock-lost') {
      if (mediaLock?.token === token &&
          [...mediaLock.frames.keys()].some((frame) => frame.contentWindow === event.source)) {
        loseLock(mediaLock);
      }
      return true;
    }
    return false;
  };

  window.addEventListener('pagehide', () => {
    const token = mediaLock?.token;
    if (token) window.__p4playerUnmount(token);
  });


''';
