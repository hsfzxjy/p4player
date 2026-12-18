const browserVideoButtonsScript = r'''

  const videoButtons = new Map(), videoButtonHosts = new WeakSet();
  let buttonLayoutFrame = 0;
  const scheduleVideoButtonLayout = () => {
    if (!videoButtons.size || buttonLayoutFrame) return;
    buttonLayoutFrame = requestAnimationFrame(() => {
      buttonLayoutFrame = 0;
      const positions = [];
      const width = innerWidth, height = innerHeight;
      for (const [video, entry] of videoButtons) {
        let transform = '';
        if (video.isConnected && !backgrounded && !within(mediaLock?.root, video)) {
          const rect = video.getBoundingClientRect();
          if (rect.width >= 48 && rect.height >= 32 &&
              rect.right > 0 && rect.bottom > 0 && rect.left < width && rect.top < height &&
              video.checkVisibility?.({checkOpacity: true, checkVisibilityCSS: true}) !== false) {
            const x = Math.max(0, rect.left, Math.min(width, rect.right) - 64);
            const y = Math.max(0, rect.top) + 4;
            transform = 'translate(' + x + 'px,' + y + 'px)';
          }
        }
        positions.push([entry, transform]);
      }
      // Finish geometry reads before changing any injected styles.
      for (const [entry, transform] of positions) {
        const {host} = entry, hidden = !transform;
        if (host.hidden !== hidden) host.hidden = hidden;
        if (transform && entry.transform !== transform) {
          host.style.transform = entry.transform = transform;
        }
      }
    });
  };
  const videoButtonResize = new ResizeObserver(scheduleVideoButtonLayout);
  let activationSerial = 0;
  const activateVideo = (video, serial = ++activationSerial, until = Date.now() + 2100) => {
    if (serial !== activationSerial || !video.isConnected || backgrounded) return;
    syncRoute();
    scanScripts();
    if (protectedVideo(video)) { schedule(); return; }
    const anchor = anchorFor(video);
    const candidates = candidatesFor(video, true);
    if (!candidates.length && Date.now() < until) {
      setTimeout(() => activateVideo(video, serial, until), 250);
      return;
    }
    safely(bridge({kind: 'activate', items: candidates.map((item) => ({...item, anchor})),
      framePath: window === window.top ? [] : [anchor]}));
  };
  const syncVideoButton = (button, isProtected) => {
    if (button.disabled === isProtected && button.textContent) return;
    button.disabled = isProtected;
    button.textContent = isProtected ? 'DRM' : '\u25b6 p4p';
    button.title = isProtected ? 'DRM-protected video: P4Player cannot take over' : 'Play in P4Player';
    button.setAttribute('aria-label', button.title);
  };
  const updateVideoButtons = (videos) => {
    const currentVideos = new Set(videos);
    for (const [video, {host}] of videoButtons) {
      if (currentVideos.has(video) && video.isConnected && host.isConnected) continue;
      host.remove();
      videoButtonResize.unobserve(video);
      videoButtons.delete(video);
      if (!video.isConnected) anchors.delete(ids.get(video));
    }
    if (!document.body) return;
    for (const video of videos) {
      const existing = videoButtons.get(video);
      if (existing) {
        syncVideoButton(existing.button, protectedVideo(video));
        continue;
      }
      const host = document.createElement('div');
      host.dataset.p4pInlineButton = anchorFor(video);
      host.style.cssText = 'all:initial;position:fixed;top:0;left:0;z-index:2147483647;display:block;width:60px;height:30px;pointer-events:none';
      host.hidden = true;
      videoButtonHosts.add(host);
      const button = document.createElement('button');
      button.type = 'button';
      syncVideoButton(button, protectedVideo(video));
      button.style.cssText = 'all:initial;box-sizing:border-box;width:100%;height:100%;border-radius:5px;background:#192332f2;color:#fff;text-align:center;font:600 13px system-ui;cursor:pointer;pointer-events:auto';
      const shadow = host.attachShadow({mode:'closed'});
      const style = document.createElement('style');
      style.textContent = ':host([hidden]){display:none!important} button:focus-visible{outline:2px solid #83c5ed;outline-offset:1px} button:enabled:hover{background:#304762!important} button:disabled{background:#303843!important;color:#fff!important;cursor:default!important}';
      shadow.append(style, button);
      for (const name of ['pointerdown', 'pointerup', 'mousedown', 'mouseup', 'dblclick']) {
        button.addEventListener(name, (event) => event.stopPropagation());
      }
      button.addEventListener('click', (event) => {
        event.preventDefault();
        event.stopPropagation();
        if (event.isTrusted && !host.hidden && !backgrounded && !within(mediaLock?.root, video)) {
          activateVideo(video);
        }
      });
      videoButtons.set(video, {host, button});
      videoButtonResize.observe(video);
      document.body.append(host);
    }
    scheduleVideoButtonLayout();
  };
  for (const type of ['scroll', 'resize']) {
    window.addEventListener(type, scheduleVideoButtonLayout, {capture:true, passive:true});
    window.visualViewport?.addEventListener(type, scheduleVideoButtonLayout);
  }

''';
