// Pan and zoom for the boundaries map on the Topology page (/topology).
//
// Each svg.boundary-map in a [data-pan-zoom] container gets its own view,
// kept in its viewBox: dragging pans it, the wheel (or a trackpad's pinch)
// zooms around the pointer, and double-clicking fits it again. Fitting shows
// the whole map, but never larger than it's drawn. A map is fitted when it's
// first shown, unless the page loaded with a box picked (/topology/:group_id):
// then it's centred on that box at its drawn size. After that a resize (the
// window's, or the panel opening beside it) keeps its zoom, and brings the
// picked box back into view. The toolbar's [data-zoom] buttons and the keys
// + - 0 act on the map showing, and Escape closes the panel a click on a box
// opens.
//
// Clicking a box pushes its URL (/topology/:group_id). On back/forward, a
// topology-navigate event (handled by BoundaryMaps) picks that URL's box, or
// closes the panel.
//
// The panel's width animates when another box's contents are patched in.
//
// A drag that pans doesn't click what it started on, so a reactor's link
// still opens on a plain click.
//
// The Flows view (/flows, FlowsPage) pans and zooms its diagram the same way,
// refitting each one patched in. On load, its list scrolls to the reactor or
// namespace in the URL fragment (from a Client box's link), or else to the
// picked command.
(() => {
  const ZOOM_IN = 8;      // how far in from fitting the whole map
  const ZOOM_OUT = 4;     // and out
  const STEP = 1.25;      // per button press or key
  const MAX_SHRINK = 2.5; // a flow diagram fits whole unless that shrinks it more than this many times
  const DRAG = 4;         // pixels moved before a press pans instead of clicking
  const PAN_MS = 300;     // ms, panning to a box picked elsewhere on the page
  const DWELL_MS = 400;   // ms a box stays hovered (from RunPage's list) before panning to it
  const views = new WeakMap();
  const attached = new WeakSet();
  const PANNED = 'svg.boundary-map, svg.flow-diagram';

  function view(svg) {
    let v = views.get(svg);
    if (v) return v;

    const parse = () => {
      const [x, y, w, h] = svg.getAttribute('viewBox').split(/[\s,]+/).map(Number);
      return { x, y, w, h };
    };
    let drawn = parse();
    let home = { ...drawn };
    let box = { ...home };
    let size = null; // its size on the page when last laid out: [width, height]
    const apply = () => svg.setAttribute('viewBox', `${box.x} ${box.y} ${box.w} ${box.h}`);
    // The running glide's number: any other move bumps it, which stops the glide.
    let gliding = 0;
    const stop = () => { gliding++; };

    // The whole map, never larger than drawn: a small map sits in the middle
    // at its own size rather than blown up to fill the window.
    const fitted = () => {
      const cw = svg.clientWidth;
      const ch = svg.clientHeight;
      if (!cw || !ch) return { ...drawn };
      const scale = Math.max(drawn.w / cw, drawn.h / ch, 1);
      const fw = cw * scale;
      const fh = ch * scale;
      return { x: drawn.x - (fw - drawn.w) / 2, y: drawn.y - (fh - drawn.h) / 2, w: fw, h: fh };
    };

    // A point on the screen, in the map's coordinates.
    const toMap = (cx, cy) => {
      const point = new DOMPoint(cx, cy).matrixTransform(svg.getScreenCTM().inverse());
      return { x: point.x, y: point.y };
    };

    v = {
      // factor > 1 zooms in, around (cx, cy) on the screen, or the middle.
      zoom(factor, cx, cy) {
        stop();
        const at = cx == null ? { x: box.x + box.w / 2, y: box.y + box.h / 2 } : toMap(cx, cy);
        const w = Math.min(Math.max(box.w / factor, home.w / ZOOM_IN), home.w * ZOOM_OUT);
        const f = box.w / w;
        box = { x: at.x - (at.x - box.x) / f, y: at.y - (at.y - box.y) / f, w: box.w / f, h: box.h / f };
        apply();
      },
      // By (dx, dy) screen pixels.
      pan(dx, dy) {
        stop();
        const scale = svg.getScreenCTM().a;
        box = { ...box, x: box.x - dx / scale, y: box.y - dy / scale };
        apply();
      },
      fit() {
        stop();
        home = fitted();
        box = { ...home };
        apply();
      },
      // After swap: keeps the zoom and moves the view by +shift+ (map units)
      // so what's on screen stays put.
      redrawn(shift) {
        stop();
        const view = { ...box };
        drawn = parse();
        home = fitted();
        box = { ...view, x: view.x + shift.x, y: view.y + shift.y };
        apply();
      },
      // First time shown: fitted, or focused on the loaded box. After that
      // the zoom and top left are kept, and the picked box stays in view.
      resized() {
        stop();
        const cw = svg.clientWidth;
        const ch = svg.clientHeight;
        if (!cw || !ch) return;
        if (!size) {
          size = [cw, ch];
          const picked = this.loadedPicked();
          // A flow diagram fits whole unless that shrinks its boxes past
          // reading (a long run): then it's around the box picked.
          const tooSmall = Math.max(drawn.w / cw, drawn.h / ch) > MAX_SHRINK;
          return picked && (svg.matches('svg.boundary-map') || tooSmall) ? this.focus(picked) : this.fit();
        }
        const scale = box.w / size[0];
        size = [cw, ch];
        home = fitted(); // the zoom limits, for the new size
        box = { x: box.x, y: box.y, w: cw * scale, h: ch * scale };
        apply();
        this.reveal();
      },
      // The picked box: a map's selected one, or a flow diagram's lit one (RunPage).
      picked() {
        return svg.querySelector('.boundary-map__node.is-selected .boundary-map__box, .flow-diagram__node.is-picked .flow-diagram__box');
      },
      // The box picked by the server (data-picked: a map box's data-node, or
      // a flow diagram box's data-step), read before Datastar may have marked it.
      loadedPicked() {
        const id = svg.closest('[data-picked]')?.dataset.picked;
        if (!id) return null;
        const key = CSS.escape(id);
        return svg.querySelector(`.boundary-map__node[data-node="${key}"] .boundary-map__box, ` +
                                 `.flow-diagram__node[data-step="${key}"] .flow-diagram__box`);
      },
      // Centres +outline+ at drawn size (or smaller, if the map fits).
      focus(outline) {
        stop();
        home = fitted(); // the zoom limits
        const r = outline.getBBox();
        const scale = Math.min(1, home.w / svg.clientWidth);
        const w = svg.clientWidth * scale;
        const h = svg.clientHeight * scale;
        box = { x: r.x + r.width / 2 - w / 2, y: r.y + r.height / 2 - h / 2, w, h };
        apply();
      },
      // Pans the least that brings +target+ (the picked box, by default) into
      // view, if it's out of it; with +glide+, eased over PAN_MS (unless the
      // user prefers reduced motion).
      reveal({ glide = false, target = this.picked() } = {}) {
        if (!target) return;
        const r = target.getBBox();
        const margin = 24 * (box.w / svg.clientWidth);
        const shift = (lo, hi, start, length) => {
          if (lo - margin < start) return lo - margin - start;
          if (hi + margin > start + length) return Math.min(hi + margin - start - length, lo - margin - start);
          return 0;
        };
        const dx = shift(r.x, r.x + r.width, box.x, box.w);
        const dy = shift(r.y, r.y + r.height, box.y, box.h);
        if (!dx && !dy) return;
        const to = { ...box, x: box.x + dx, y: box.y + dy };
        if (!glide || matchMedia('(prefers-reduced-motion: reduce)').matches) {
          stop();
          box = to;
          return apply();
        }
        const id = ++gliding;
        const from = { ...box };
        const t0 = performance.now();
        const frame = (now) => {
          if (id !== gliding) return;
          const t = Math.min(1, (now - t0) / PAN_MS);
          const e = 1 - (1 - t) ** 3; // ease out
          box = { ...to, x: from.x + (to.x - from.x) * e, y: from.y + (to.y - from.y) * e };
          apply();
          if (t < 1) requestAnimationFrame(frame);
        };
        requestAnimationFrame(frame);
      }
    };
    views.set(svg, v);
    return v;
  }

  function attach(svg) {
    if (attached.has(svg)) return;
    attached.add(svg);
    new ResizeObserver(() => view(svg).resized()).observe(svg);
    // A flow diagram's box lit (picked or hovered elsewhere on the page,
    // as RunPage's list does): panned into view if it's out of it.
    if (svg.matches('svg.flow-diagram')) {
      // A box newly picked glides into view at once. One newly lit but not
      // picked (hovered in the list) glides in only if it's still lit after
      // DWELL_MS, so sweeping over the list pans nothing; the picked box lit
      // again as the pointer leaves the list doesn't pan back either.
      const gained = (r, name) => r.target.classList?.contains(name) && !` ${r.oldValue || ''} `.includes(` ${name} `);
      let dwell = null;
      new MutationObserver((records) => {
        if (records.some((r) => gained(r, 'is-picked'))) {
          clearTimeout(dwell);
          return requestAnimationFrame(() => view(svg).reveal({ glide: true }));
        }
        const hovered = records.find((r) => gained(r, 'is-lit') && !r.target.classList.contains('is-picked'))?.target;
        if (!hovered) return;
        clearTimeout(dwell);
        dwell = setTimeout(() => {
          if (hovered.classList.contains('is-lit')) view(svg).reveal({ glide: true, target: hovered.querySelector('.flow-diagram__box') });
        }, DWELL_MS);
      }).observe(svg, { subtree: true, attributeFilter: ['class'], attributeOldValue: true });
    }
    svg.addEventListener('wheel', (e) => {
      e.preventDefault();
      // Pinches come as wheel events with ctrlKey, and smaller deltas.
      view(svg).zoom(Math.exp(-e.deltaY * (e.ctrlKey ? 0.01 : 0.0015)), e.clientX, e.clientY);
    }, { passive: false });

    let press = null;
    svg.addEventListener('pointerdown', (e) => {
      if (e.button !== 0) return;
      // No text selection (nor a double-click's word selection) starting
      // here and spreading over the page as the pointer moves: the browser
      // starts one before a press is known to pan. A click still fires.
      e.preventDefault();
      window.getSelection()?.removeAllRanges();
      press = { x: e.clientX, y: e.clientY, id: e.pointerId, panning: false };
    });
    // Nor the native drag of a box's link.
    svg.addEventListener('dragstart', (e) => e.preventDefault());
    svg.addEventListener('pointermove', (e) => {
      if (!press || e.pointerId !== press.id) return;
      const dx = e.clientX - press.x;
      const dy = e.clientY - press.y;
      if (!press.panning) {
        if (Math.hypot(dx, dy) < DRAG) return;
        press.panning = true;
        svg.setPointerCapture(e.pointerId);
        svg.classList.add('is-panning');
      }
      view(svg).pan(dx, dy);
      press.x = e.clientX;
      press.y = e.clientY;
    });
    const release = () => {
      if (press?.panning) {
        svg.classList.remove('is-panning');
        // The click a drag ends with isn't one.
        svg.addEventListener('click', (e) => { e.preventDefault(); e.stopPropagation(); }, { capture: true, once: true });
      }
      press = null;
    };
    svg.addEventListener('pointerup', release);
    svg.addEventListener('pointercancel', release);
    svg.addEventListener('dblclick', (e) => {
      e.preventDefault();
      view(svg).fit();
    });
  }

  // The map the switches show now.
  const showing = (root) => [...root.querySelectorAll(PANNED)].find((svg) => svg.getClientRects().length > 0);

  // CSS can't transition a fit-content width, so set the old width in px,
  // then the new one, then go back to fit-content once it settles.
  function animateWidth(panel) {
    // Last laid-out width. ResizeObserver runs after the next paint, so
    // this still holds the pre-patch width when the mutation fires.
    let last = 0;
    new ResizeObserver(([entry]) => {
      const width = entry.borderBoxSize?.[0]?.inlineSize ?? panel.getBoundingClientRect().width;
      if (width > 0) last = width;
    }).observe(panel);

    new MutationObserver((mutations) => {
      // Content changes only: ignore its own class and the width set here.
      if (!panel.classList.contains('is-open') || mutations.every((m) => m.target === panel)) return;
      if (matchMedia('(prefers-reduced-motion: reduce)').matches) return;
      const from = last;
      panel.style.width = '';
      const to = panel.getBoundingClientRect().width;
      if (!from || !to || Math.abs(to - from) < 1) return;
      panel.style.width = `${from}px`;
      panel.getBoundingClientRect(); // laid out at that, for the change to it to transition
      panel.style.width = `${to}px`;
    }).observe(panel, { childList: true, subtree: true, characterData: true, attributes: true });

    // Back to fit-content when done, unless a newer transition took over
    // (transitioncancel fires after the next one starts).
    const settle = (e) => {
      if (e.target !== panel || e.propertyName !== 'width') return;
      if (panel.getAnimations().some((a) => a.transitionProperty === 'width')) return;
      panel.style.width = '';
    };
    panel.addEventListener('transitionend', settle);
    panel.addEventListener('transitioncancel', settle);
  }

  // On back/forward, picks the box named by the path segment after the
  // map's URL, or none.
  function followHistory(root) {
    if (!root.dataset.topologyUrl) return;
    const base = new URL(root.dataset.topologyUrl, location).pathname.replace(/\/+$/, '');
    window.addEventListener('popstate', () => {
      const path = location.pathname.replace(/\/+$/, '');
      const rest = path.startsWith(`${base}/`) ? path.slice(base.length + 1) : '';
      const id = rest && !rest.includes('/') ? decodeURIComponent(rest) : '';
      // ?history=pop: the browser already has this URL, so don't push it.
      const url = id ? `${base}/${rest}?history=pop` : null;
      window.dispatchEvent(new CustomEvent('topology-navigate', { detail: { id, url } }));
    });
  }

  // ---- Swapping in a new map (BoundaryMaps::Diagram) ----

  const GLIDE = 380; // ms, boxes from where they were to where they are
  const easing = 'cubic-bezier(0.32, 0.72, 0, 1)';

  // The namespace a group_id is in (Boundaries::Grouped.key).
  const namespaceOf = (id) => (id.includes('.') ? `${id.split('.')[0]}.*` : id);

  // Each box and frame's bounds in map units, by id. A frame uses its
  // namespace's id, the same as its collapsed box.
  function places(svg) {
    const out = new Map();
    svg.querySelectorAll('[data-node], [data-frame]').forEach((el) => {
      const shape = el.querySelector(':scope > .boundary-map__box, :scope > .boundary-map__frame-box');
      if (!shape) return;
      const { x, y, width: w, height: h } = shape.getBBox();
      out.set(el.dataset.node ?? el.dataset.frame, { el, x, y, w, h, cx: x + w / 2, cy: y + h / 2 });
    });
    return out;
  }

  // Each box's current centre, by id. Sent to the server so a re-layout
  // (BoundaryMaps::Diagram.refresh) moves boxes as little as possible.
  window.topologyPositions = () => {
    const svg = document.querySelector('[data-pan-zoom] #topology-map svg.boundary-map');
    if (!svg) return {};
    const out = {};
    places(svg).forEach((place, id) => {
      if (place.el.matches('[data-node]')) out[id] = [Math.round(place.cx), Math.round(place.cy)];
    });
    return out;
  };

  // How far the anchor box moved (else the picked box, else any box in
  // both), so the view can follow it.
  function shiftOf(before, after, anchor, svg) {
    const picked = svg.querySelector('.is-selected')?.closest('[data-node]')?.dataset.node;
    const id = [anchor, picked, ...after.keys()].find((k) => k && before.has(k) && after.has(k));
    if (!id) return { x: 0, y: 0 };
    return { x: after.get(id).cx - before.get(id).cx, y: after.get(id).cy - before.get(id).cy };
  }

  // Animates boxes and frames from their old places (new ones from their
  // namespace's box) by transforming them back, then releasing. Lines and
  // labels fade in afterwards.
  function glide(svg, before, after, shift) {
    if (matchMedia('(prefers-reduced-motion: reduce)').matches) return;
    const moving = [];
    after.forEach((to, id) => {
      const from = before.get(id) ?? before.get(namespaceOf(id));
      const el = to.el;
      if (from) {
        const dx = from.cx + shift.x - to.cx;
        const dy = from.cy + shift.y - to.cy;
        const sx = from.w / to.w;
        const sy = from.h / to.h;
        if (Math.abs(dx) < 0.5 && Math.abs(dy) < 0.5 && Math.abs(sx - 1) < 0.01 && Math.abs(sy - 1) < 0.01) return;
        el.style.transformOrigin = `${to.cx}px ${to.cy}px`;
        el.style.transform = `translate(${dx}px, ${dy}px) scale(${sx}, ${sy})`;
        // Coming out of its namespace's box: fade in too.
        if (!before.has(id)) el.style.opacity = '0';
      } else {
        el.style.opacity = '0';
      }
      moving.push(el);
    });
    const lines = svg.querySelectorAll('.boundary-map__edge, .boundary-map__label');
    lines.forEach((el) => { el.style.opacity = '0'; });

    svg.getBoundingClientRect(); // laid out where they were, for the change to transition
    moving.forEach((el) => {
      el.style.transition = `transform ${GLIDE}ms ${easing}, opacity ${GLIDE}ms ease`;
      el.style.transform = '';
      el.style.opacity = '';
    });
    lines.forEach((el) => {
      el.style.transition = `opacity 220ms ease ${GLIDE * 0.6}ms`;
      el.style.opacity = '';
    });
    setTimeout(() => {
      [...moving, ...lines].forEach((el) => {
        el.style.transition = '';
        el.style.transformOrigin = '';
      });
    }, GLIDE + 300);
  }

  // Moves the map the server patched into the hidden staging element into
  // the page's svg, keeping its listeners and view.
  function swap(root, staging) {
    const canvas = root.querySelector('#topology-map');
    const incoming = staging.querySelector('svg.boundary-map');
    const current = canvas?.querySelector('svg.boundary-map');
    if (!canvas) return;
    if (!incoming || !current) {
      // To or from an empty map: no view to keep.
      canvas.replaceChildren(...staging.childNodes);
      const svg = canvas.querySelector('svg.boundary-map');
      if (svg) attach(svg);
      return;
    }
    const before = places(current);
    for (const name of ['viewBox', 'width', 'height', 'style', 'aria-label']) {
      const value = incoming.getAttribute(name);
      if (value == null) current.removeAttribute(name);
      else current.setAttribute(name, value);
    }
    current.replaceChildren(...incoming.childNodes);
    staging.replaceChildren();
    const after = places(current);
    const shift = shiftOf(before, after, staging.dataset.anchor, current);
    view(current).redrawn(shift);
    glide(current, before, after, shift);
  }

  function watchStaging(root) {
    const staging = root.querySelector('#topology-map-next');
    if (!staging) return;
    new MutationObserver(() => {
      if (staging.childElementCount) swap(root, staging);
    }).observe(staging, { childList: true });
  }

  // ---- The Flows view ----

  // After each flows patch the server sends flows-patched (FlowsPage.patched):
  // refit the diagram and scroll the picked command into view. Observing the
  // svg instead would fire on our own viewBox changes.
  function watchFlows(root) {
    if (!root.querySelector('.flows-view__main')) return;
    window.addEventListener('flows-patched', () => requestAnimationFrame(() => {
      root.querySelector('.flows-list__command.is-selected')?.scrollIntoView({ block: 'nearest' });
      const svg = root.querySelector('svg.flow-diagram');
      if (!svg) return;
      attach(svg);
      views.delete(svg);
      view(svg).fit();
    }));
  }

  // Scrolls the list to the URL fragment's reactor or namespace, or else to
  // the picked command (or run message).
  function scrollList(root) {
    const list = root.querySelector('.flows-list');
    if (!list) return;
    let key = '';
    if (location.hash) {
      try { key = decodeURIComponent(location.hash.slice(1)); } catch { key = ''; }
    }
    const target = key && list.querySelector(`[data-flows-anchor="${CSS.escape(key)}"]`);
    if (target) {
      list.scrollTop += target.getBoundingClientRect().top - list.getBoundingClientRect().top;
      target.classList.add('is-target');
      return;
    }
    list.querySelector('.flows-list__command.is-selected, .run-list__message.is-picked')?.scrollIntoView({ block: 'nearest' });
  }

  function init(root) {
    root.querySelectorAll(PANNED).forEach(attach);
    watchStaging(root);
    watchFlows(root);
    scrollList(root);
    const panel = root.querySelector('.reactor-panel');
    if (panel) animateWidth(panel);
    followHistory(root);

    root.addEventListener('click', (e) => {
      // A box picked with the panel already open: no resize to reveal it.
      const node = e.target.closest?.('.boundary-map__node');
      if (node) {
        const svg = node.closest('svg.boundary-map');
        requestAnimationFrame(() => requestAnimationFrame(() => view(svg).reveal()));
        return;
      }
      const button = e.target.closest('[data-zoom]');
      if (!button) return;

      const svg = showing(root);
      if (!svg) return;
      const v = view(svg);
      ({ in: () => v.zoom(STEP), out: () => v.zoom(1 / STEP), fit: () => v.fit() })[button.dataset.zoom]?.();
    });

    document.addEventListener('keydown', (e) => {
      if (e.metaKey || e.ctrlKey || e.altKey || e.target.closest?.('input, textarea, select, [contenteditable]')) return;
      const svg = showing(root);
      const v = svg && view(svg);
      switch (e.key) {
        case '+': case '=': v?.zoom(STEP); break;
        case '-': case '_': v?.zoom(1 / STEP); break;
        case '0': v?.fit(); break;
        // Closes a picked box's panel, as its button does (the button sets
        // the Datastar signal, which this script doesn't touch).
        case 'Escape': {
          // An open message schema dialog closes first, by itself.
          if (document.querySelector(':popover-open')) return;
          const close = root.querySelector('.reactor-panel__close');
          if (!close || !close.getClientRects().length) return;
          close.click();
          break;
        }
        default: return;
      }
      e.preventDefault();
    });
  }

  const start = () => document.querySelectorAll('[data-pan-zoom]').forEach(init);
  if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', start);
  else start();
})();
