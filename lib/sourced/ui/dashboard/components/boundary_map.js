// Pan and zoom for the boundaries map on the Topology page (/topology).
//
// Each svg.boundary-map in a [data-pan-zoom] container gets its own view,
// kept in its viewBox: dragging pans it, the wheel (or a trackpad's pinch)
// zooms around the pointer, and double-clicking fits it again. Fitting shows
// the whole map, but never larger than it's drawn. A map is fitted when it's
// first shown, unless a box is picked already (the page loaded at its URL,
// /topology/:group_id): then it's shown at its drawn size, around that box,
// rather than shrunk to fit the lot beside the panel. After that a resize (the window's, or the panel opening
// beside it) keeps its zoom, and brings the picked box back into view. The toolbar's
// [data-zoom] buttons and the keys + - 0 act on the map showing, and Escape
// closes the panel a click on a box opens.
//
// A box's panel has its own URL (/topology/:group_id), which a click on it
// pushes onto the history. The back and forward buttons pick the box of the
// URL they go to, or close the panel for the map's own, with the
// topology-navigate event the map's root listens for (BoundaryMaps).
//
// The panel is as wide as its contents need: as a click on another box
// patches its contents in, its width moves from the last box's to the new
// one's (the stylesheet's transition), rather than jumping.
//
// A drag that pans doesn't click what it started on, so a reactor's link
// still opens on a plain click.
//
// The Flows view (/flows, FlowsPage) pans and zooms its flow diagram the
// same way: each command picked patches a new one in, fitted as it comes.
// Its list of commands scrolls, as the page loads, to the reactor or
// namespace a Client box on the map was clicked for (the URL's fragment), or
// else to the command picked.
(() => {
  const ZOOM_IN = 8;      // how far in from fitting the whole map
  const ZOOM_OUT = 4;     // and out
  const STEP = 1.25;      // per button press or key
  const DRAG = 4;         // pixels moved before a press pans instead of clicking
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
        const at = cx == null ? { x: box.x + box.w / 2, y: box.y + box.h / 2 } : toMap(cx, cy);
        const w = Math.min(Math.max(box.w / factor, home.w / ZOOM_IN), home.w * ZOOM_OUT);
        const f = box.w / w;
        box = { x: at.x - (at.x - box.x) / f, y: at.y - (at.y - box.y) / f, w: box.w / f, h: box.h / f };
        apply();
      },
      // By (dx, dy) screen pixels.
      pan(dx, dy) {
        const scale = svg.getScreenCTM().a;
        box = { ...box, x: box.x - dx / scale, y: box.y - dy / scale };
        apply();
      },
      fit() {
        home = fitted();
        box = { ...home };
        apply();
      },
      // Its drawing replaced (swap): the new one's whole, and the view at
      // the same zoom, moved by +shift+ (in the map's units) so what's on
      // the screen stays where it was.
      redrawn(shift) {
        const view = { ...box };
        drawn = parse();
        home = fitted();
        box = { ...view, x: view.x + shift.x, y: view.y + shift.y };
        apply();
      },
      // Its size changed: fitted the first time it's shown (or around the box
      // picked, at its drawn size), and after that
      // kept at its zoom, its top left where it was, as the window resizes
      // or the panel opens beside it. The box picked stays in view.
      resized() {
        const cw = svg.clientWidth;
        const ch = svg.clientHeight;
        if (!cw || !ch) return;
        if (!size) {
          size = [cw, ch];
          return this.loadedPicked() ? this.focus(this.loadedPicked()) : this.fit();
        }
        const scale = box.w / size[0];
        size = [cw, ch];
        home = fitted(); // the zoom limits, for the new size
        box = { x: box.x, y: box.y, w: cw * scale, h: ch * scale };
        apply();
        this.reveal();
      },
      // The picked box's outline, if one is picked in this map.
      picked() {
        return svg.querySelector('.boundary-map__node.is-selected .boundary-map__box');
      },
      // The box the page loaded picked (data-picked on the map's root, as
      // the server rendered it, before Datastar may have lit it).
      loadedPicked() {
        const id = svg.closest('[data-picked]')?.dataset.picked;
        return id ? svg.querySelector(`.boundary-map__node[data-node="${CSS.escape(id)}"] .boundary-map__box`) : null;
      },
      // At its drawn size (or the whole map, if that's smaller still), with
      // +outline+ (a box's) in the middle.
      focus(outline) {
        home = fitted(); // the zoom limits
        const r = outline.getBBox();
        const scale = Math.min(1, home.w / svg.clientWidth);
        const w = svg.clientWidth * scale;
        const h = svg.clientHeight * scale;
        box = { x: r.x + r.width / 2 - w / 2, y: r.y + r.height / 2 - h / 2, w, h };
        apply();
      },
      // Pans the least that brings the picked box into view, if it's out of it.
      reveal() {
        const picked = this.picked();
        if (!picked) return;
        const r = picked.getBBox();
        const margin = 24 * (box.w / svg.clientWidth);
        const shift = (lo, hi, start, length) => {
          if (lo - margin < start) return lo - margin - start;
          if (hi + margin > start + length) return Math.min(hi + margin - start - length, lo - margin - start);
          return 0;
        };
        const dx = shift(r.x, r.x + r.width, box.x, box.w);
        const dy = shift(r.y, r.y + r.height, box.y, box.h);
        if (!dx && !dy) return;
        box = { ...box, x: box.x + dx, y: box.y + dy };
        apply();
      }
    };
    views.set(svg, v);
    return v;
  }

  function attach(svg) {
    if (attached.has(svg)) return;
    attached.add(svg);
    new ResizeObserver(() => view(svg).resized()).observe(svg);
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

  // fit-content is the panel's width whatever is in it, so nothing changes
  // for a transition to move: the width it had is set, and then the width it
  // now wants, and once there it's left to fit-content again.
  function animateWidth(panel) {
    // Its width as last laid out: before a patch changes it (observers run
    // as the page is next drawn, after the patch), and as it's moving, every
    // frame of it.
    let last = 0;
    new ResizeObserver(([entry]) => {
      const width = entry.borderBoxSize?.[0]?.inlineSize ?? panel.getBoundingClientRect().width;
      if (width > 0) last = width;
    }).observe(panel);

    new MutationObserver((mutations) => {
      // Only a change to its contents: not its own class, opening or
      // closing it, nor the width set here.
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

    // Once there, back to fit-content. Not when the width moving was cut
    // short by another (its cancel comes after the next one has started).
    const settle = (e) => {
      if (e.target !== panel || e.propertyName !== 'width') return;
      if (panel.getAnimations().some((a) => a.transitionProperty === 'width')) return;
      panel.style.width = '';
    };
    panel.addEventListener('transitionend', settle);
    panel.addEventListener('transitioncancel', settle);
  }

  // The box picked at the URL the history moved to: the path segment after
  // the map's own, or none.
  function followHistory(root) {
    if (!root.dataset.topologyUrl) return;
    const base = new URL(root.dataset.topologyUrl, location).pathname.replace(/\/+$/, '');
    window.addEventListener('popstate', () => {
      const path = location.pathname.replace(/\/+$/, '');
      const rest = path.startsWith(`${base}/`) ? path.slice(base.length + 1) : '';
      const id = rest && !rest.includes('/') ? decodeURIComponent(rest) : '';
      // ?history=pop: the URL is the browser's already, nothing to push.
      const url = id ? `${base}/${rest}?history=pop` : null;
      window.dispatchEvent(new CustomEvent('topology-navigate', { detail: { id, url } }));
    });
  }

  // ---- A new map moved in (BoundaryMaps::Diagram) ----

  const GLIDE = 380; // ms, boxes from where they were to where they are
  const easing = 'cubic-bezier(0.32, 0.72, 0, 1)';

  // The namespace a group_id is in (Boundaries::Grouped.key).
  const namespaceOf = (id) => (id.includes('.') ? `${id.split('.')[0]}.*` : id);

  // Each box and frame drawn, by its id (a frame's is its namespace's, as
  // the box it collapses into): where it is, in the map's units.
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

  // Where each box's middle is drawn now, by its id: for the server to lay
  // the map out again from (BoundaryMaps::Diagram.refresh), so boxes move
  // only as far as they must.
  window.topologyPositions = () => {
    const svg = document.querySelector('[data-pan-zoom] #topology-map svg.boundary-map');
    if (!svg) return {};
    const out = {};
    places(svg).forEach((place, id) => {
      if (place.el.matches('[data-node]')) out[id] = [Math.round(place.cx), Math.round(place.cy)];
    });
    return out;
  };

  // How far the drawing moved under the box the change was made at (or, if
  // it's gone, the picked one, or any still there): the view moves with it.
  function shiftOf(before, after, anchor, svg) {
    const picked = svg.querySelector('.is-selected')?.closest('[data-node]')?.dataset.node;
    const id = [anchor, picked, ...after.keys()].find((k) => k && before.has(k) && after.has(k));
    if (!id) return { x: 0, y: 0 };
    return { x: after.get(id).cx - before.get(id).cx, y: after.get(id).cy - before.get(id).cy };
  }

  // Each box and frame from where it was (or, new, from the box of the
  // namespace it came out of) to where it is: transformed back there, and
  // then let go. Lines and labels, redrawn, fade in once they're settled.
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
        // Out of its namespace's box: from nothing, as well as from there.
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

  // The map the server sent into the hidden element, moved into the page:
  // into the svg there (keeping its listeners and its view), its boxes
  // gliding from where they were.
  function swap(root, staging) {
    const canvas = root.querySelector('#topology-map');
    const incoming = staging.querySelector('svg.boundary-map');
    const current = canvas?.querySelector('svg.boundary-map');
    if (!canvas) return;
    if (!incoming || !current) {
      // To or from a map with nothing in it: no view to keep.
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

  // A command's flows patched in: a new drawing, or the last one morphed
  // into it (its viewBox the server's again, even when nothing else
  // changed), either way fitted afresh, and the command they start from,
  // picked in the list, brought into view. The server says so after each patch
  // (the flows-patched event: FlowsPage.patched), rather than this watching
  // the drawing, as fitting it changes its viewBox too.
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

  // The list scrolled to a reactor's or namespace's commands, at its top,
  // or else to the command picked.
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
    list.querySelector('.flows-list__command.is-selected')?.scrollIntoView({ block: 'nearest' });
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
