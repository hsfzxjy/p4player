const browserShadowMediaScript = r'''

  const openMediaRoots = new Map();
  const boundMediaRoots = new WeakSet();
  const within = (scope, node) => {
    if (!scope || !node) return false;
    for (let current = node; current; current = current.getRootNode?.().host) {
      if (scope.contains(current)) return true;
    }
    return false;
  };

  const mediaQuery = (scope, selector) => {
    const matches = [...scope.querySelectorAll(selector)];
    for (const root of openMediaRoots.keys()) {
      if (root.host.isConnected && within(scope, root.host)) {
        matches.push(...root.querySelectorAll(selector));
      }
    }
    return matches;
  };

  const observeMediaRoot = (root) => {
    if (openMediaRoots.has(root)) return;
    const observer = new MutationObserver(observeMediaChanges);
    openMediaRoots.set(root, observer);
    observer.observe(root, mediaMutationOptions);
    if (!boundMediaRoots.has(root)) {
      boundMediaRoots.add(root);
      bindMediaEvents(root);
      root.addEventListener('scroll', scheduleLayout, {capture:true, passive:true});
      root.addEventListener('scroll', scheduleVideoButtonLayout, {capture:true, passive:true});
    }
    schedule();
  };

  const findOpenMediaRoots = (node) => {
    if (node.shadowRoot) {
      observeMediaRoot(node.shadowRoot);
      findOpenMediaRoots(node.shadowRoot);
    }
    for (const child of node.querySelectorAll('*')) {
      if (child.shadowRoot) {
        observeMediaRoot(child.shadowRoot);
        findOpenMediaRoots(child.shadowRoot);
      }
    }
  };

  const installOpenMediaRoots = () => {
    findOpenMediaRoots(document);
    const original = Element.prototype.attachShadow;
    // An open shadow root can be attached to an existing node without a
    // document mutation. Keep closed roots private and return the native result.
    Element.prototype.attachShadow = function(init) {
      const root = Reflect.apply(original, this, [init]);
      if (root.mode === 'open') observeMediaRoot(root);
      return root;
    };
  };

''';
