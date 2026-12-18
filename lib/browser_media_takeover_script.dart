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
    if (!mediaLock || (!within(mediaLock.root, media) &&
        !mediaLock.extra.has(media))) return false;
    if (!mediaLock.states.has(media)) {
      mediaLock.states.set(media, {muted: media.muted, resume: !media.paused && !media.ended});
    }
    try {
      if (!media.muted) media.muted = true;
      if (!media.paused) media.pause();
      if (media.muted && media.paused) return true;
    } catch (_) {
      // A page can override a media method. Verify before keeping the lock.
    }
    loseLock(mediaLock);
    return false;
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
    const lock = mediaLock = {root, token, framePath, source, extra: new Set(),
      position: Number.isFinite(start) ? start : 0,
      states: new Map(), frames: new Map(), observer: null};
    const quiet = media.map(suppress).every(Boolean);
    for (const frame of frames) watchLockedFrame(lock, frame);
    observeLockedRoot(lock);
    const children = await Promise.all(frames.map((frame) => askFrame(frame, token, framePath, source)));
    lock.childDetails = children.length === 1 && children[0].ok ? children[0].details : null;
    lock.position ||= children.find((child) => Number.isFinite(child.position) && child.position > 0)?.position ?? 0;
    return mediaLock === lock && !lock.lost && quiet && children.every((child) => child.ok === true);
  };

  const watchLockedFrame = (lock, frame) => {
    const onLoad = () => recheckFrame(lock, frame, onLoad);
    lock.frames.set(frame, onLoad);
    frame.addEventListener('load', onLoad);
    return onLoad;
  };

  const recheckFrame = (lock, frame, handler) => {
    if (mediaLock !== lock || lock.lost || !frame.contentWindow) return;
    const child = frame.contentWindow;
    // Invalidate an earlier acknowledgement on frame reload. Do not let a
    // replacement frame inherit the old frame's suppression guarantee.
    pendingLocks.get(child)?.finish({ok: false, superseded: true});
    askFrame(frame, lock.token, lock.framePath, lock.source).then((result) => {
      if (mediaLock !== lock || !frame.isConnected ||
          lock.frames.get(frame) !== handler || result.superseded) return;
      if (!result.ok) loseLock(lock);
    });
  };

  const observeLockedRoot = (lock) => {
    const {root, framePath} = lock;
    lock.observer?.disconnect();
    lock.observer = new MutationObserver((records) => {
      if (!records.some(({addedNodes, removedNodes}) =>
          mediaTreeChanged(addedNodes, 'video,audio,iframe') ||
          mediaTreeChanged(removedNodes, 'video,audio,iframe'))) return;
      for (const [item, state] of lock.states) {
        if (!within(root, item) && !lock.extra.has(item)) {
          lock.states.delete(item);
          item.muted = state.muted;
        }
      }
      for (const item of domMedia(root)) {
        if (protectedVideo(item)) { loseLock(lock); return; }
        suppress(item);
      }
      for (const [frame, handler] of lock.frames) {
        if (within(root, frame)) continue;
        frame.removeEventListener('load', handler);
        lock.frames.delete(frame);
      }
      for (const frame of domFrames(root, framePath !== null)) {
        if (!lock.frames.has(frame)) recheckFrame(lock, frame, watchLockedFrame(lock, frame));
      }
    });
    const lockOptions = {childList: true, subtree: true};
    lock.observer.observe(root, lockOptions);
    for (const shadow of openMediaRoots.keys()) {
      if (within(root, shadow.host)) lock.observer.observe(shadow, lockOptions);
    }
  };

  const restoreSurface = ({surface, opacity, priority, inert}) => {
    if (opacity) surface.style.setProperty('opacity', opacity, priority);
    else surface.style.removeProperty('opacity');
    surface.inert = inert;
  };

  const mountSurface = (state, element, surface) => {
    Object.assign(state, {element, surface, opacity: surface.style.getPropertyValue('opacity'),
      priority: surface.style.getPropertyPriority('opacity'), inert: surface.inert});
    surface.style.setProperty('opacity', '0', 'important');
    surface.inert = true;
    scheduleVideoButtonLayout();
    observer?.disconnect();
    observer = new ResizeObserver(scheduleLayout);
    observer.observe(element);
    if (document.body) observer.observe(document.body);
  };

  window.__p4playerUnmount = (token = mounted?.token, resume = false) => {
    if (mounted?.token === token && mounted) {
      restoreSurface(mounted);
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

  // A replacement is eligible only with independently bound evidence. In
  // particular, the single-video/unbound-network-source heuristic used for
  // initial discovery is not sufficient to move an already playing overlay.
  const matchesLockedSource = (video, source) => {
    if (!source || !video.matches?.('video')) return false;
    const direct = [video.currentSrc, video.getAttribute('src'),
      ...Array.from(video.querySelectorAll('source[src]'), (item) => item.getAttribute('src'))];
    return direct.some((item) => item && urlFor(item)?.href === source) ||
      anchors.get(all.get(source)?.anchor) === video;
  };

  const recoverMounted = () => {
    const state = mounted, lock = mediaLock;
    const current = state?.element ?? lock?.target;
    if (!current || !lock || lock.lost || (state && lock.token !== state.token) ||
        usable(current, true) || !current.matches('video') || lock.frames.size) return;
    const candidates = mediaQuery(document, 'video').filter((video) =>
      usable(video, true) && matchesLockedSource(video, lock.source));
    if (candidates.length !== 1) return;
    const target = candidates[0], surface = playerSurface(target);
    if (protectedArea(target) || domMedia(surface).some(protectedVideo)) {
      loseLock(lock);
      return;
    }
    if (domFrames(surface, true).length) {
      loseLock(lock);
      return;
    }
    if (state) restoreSurface(state);
    lock.target = target;
    lock.root = surface;
    observeLockedRoot(lock);
    if (!domMedia(surface).map(suppress).every(Boolean)) return;
    if (state) mountSurface(state, target, surface);
  };

  // An exact replacement may begin playing before layout runs. Suppress it
  // immediately, even if several equal candidates prevent safe reattachment.
  const suppressReplacement = (media) => {
    const lock = mediaLock, target = mounted?.element ?? lock?.target;
    if (!lock || !target || usable(target, true) ||
        !matchesLockedSource(media, lock.source)) return false;
    if (protectedVideo(media)) {
      loseLock(lock);
      return true;
    }
    lock.extra.add(media);
    suppress(media);
    recoverMounted();
    return true;
  };

  const lockedVideoDetails = (lock, fallback) => {
    // A discovery anchor can be a player wrapper rather than its iframe.
    // Read the single frame that actually acknowledged the lock.
    const frame = lock.frames.size === 1 ? lock.frames.keys().next().value : null;
    return mergeVideoDetails(safeVideoDetails(frame ?? fallback, undefined, lock.source), lock.childDetails);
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
    const details = lockedVideoDetails(mediaLock, element);
    mounted = {id, token};
    mountSurface(mounted, element, surface);
    mounted.bounds = layout();
    return {...mounted.bounds, position: mediaLock.position, details};
  };

  const takeoverMessage = (event, message) => {
    const {kind, token} = message;
    const parent = event.source === window.parent && window !== window.top;
    if (kind === 'lock' && parent && typeof token === 'string') {
      const path = Array.isArray(message.framePath) ? message.framePath : null;
      const target = path?.length === 1 ? recoverVideo(path[0], message.source) :
        path?.length ? anchors.get(path[0]) : null;
      if (mediaLock?.token === token && !mediaLock.lost) {
        const lock = mediaLock;
        recoverMounted();
        if (lock.root?.isConnected && domMedia(lock.root).map(suppress).every(Boolean) &&
            !lock.lost) {
          post(event.source, 'locked', token, {ok: true, position: lock.position,
            details: lockedVideoDetails(lock, lock.target)});
          return true;
        }
        releaseMedia(token);
      }
      const root = path === null ? document.documentElement :
        usable(target, true) &&
        (path.length > 1 ? target.matches('iframe') : target.matches('video')) ? playerSurface(target) : null;
      const acquire = root ? acquireMedia(root, token, path?.slice(1) ?? null, message.source) :
        Promise.resolve(false);
      scheduleVideoButtonLayout();
      acquire.then((acquired) => {
        const ok = acquired && mediaLock?.token === token;
        if (!ok) releaseMedia(token, true);
        else if (target?.matches('video')) mediaLock.target = target;
        post(event.source, 'locked', token, {ok, position: ok ? mediaLock.position : 0,
          details: ok ? lockedVideoDetails(mediaLock, target ?? domMedia(root).find(x => x.matches('video'))) : null});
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
