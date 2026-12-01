// startups.gallery: a direct link to each startup's own website on every
// company card, so you don't have to open the profile and then click
// "Visit Website".
//
// The address lives only on the profile page (/companies/<slug>). When a
// card comes near the screen, its profile is fetched in the background (a
// few at a time), the "Visit Website" link is read out of it, and a small
// pill with the site's domain is put at the top right of the card's
// picture. Addresses are kept for 30 days, so cards you've seen before get
// their pill at once. Works wherever company cards appear: the index,
// categories, investors and the similar companies on a profile.
(() => {
  if (window.__snagStartupsGallery || window.top !== window) return;
  window.__snagStartupsGallery = true;

  const CARD = 'a[href*="/companies/"]';
  const KEEP_MS = 30 * 24 * 3600 * 1000;
  const MAX_AT_ONCE = 3;

  const slugOf = (a) => {
    const m = (a.getAttribute("href") || "").match(/\/companies\/([^/?#]+)/);
    return m ? m[1] : "";
  };

  // ---------- Finding the address ----------

  const known = new Map();   // slug -> url ("" when the profile has none)
  const waiting = new Map(); // slug -> [resolve]

  async function cached(slug) {
    try {
      const key = "sg:" + slug;
      const got = (await chrome.storage.local.get(key))[key];
      if (got && Date.now() - got.t < KEEP_MS) return got.url;
    } catch (e) { /* storage unavailable: fetch instead */ }
    return null;
  }

  async function remember(slug, url) {
    known.set(slug, url);
    try { await chrome.storage.local.set({ ["sg:" + slug]: { url, t: Date.now() } }); } catch (e) {}
  }

  // The profile's "Visit Website" link; failing that, its first link to
  // another site that isn't a social profile, a job board or the gallery.
  function websiteIn(html) {
    const doc = new DOMParser().parseFromString(html, "text/html");
    const links = [...doc.querySelectorAll('a[href^="http"]')];
    const visit = links.find((a) => /visit\s+website|view\s+website/i.test(a.textContent || ""));
    if (visit) return visit.getAttribute("href");
    const skip = /startups\.gallery|framer\.|twitter\.com|x\.com|linkedin\.com|instagram\.com|facebook\.com|youtube\.com|tiktok\.com|crunchbase|ashbyhq|greenhouse|lever\.co|workable|wellfound/i;
    const other = links.find((a) => !skip.test(a.getAttribute("href")));
    return other ? other.getAttribute("href") : "";
  }

  const queue = [];
  let running = 0;

  function lookup(slug) {
    if (known.has(slug)) return Promise.resolve(known.get(slug));
    return new Promise((resolve) => {
      if (waiting.has(slug)) { waiting.get(slug).push(resolve); return; }
      waiting.set(slug, [resolve]);
      queue.push(slug);
      pump();
    });
  }

  function finish(slug, url) {
    for (const r of waiting.get(slug) || []) r(url);
    waiting.delete(slug);
  }

  async function pump() {
    while (running < MAX_AT_ONCE && queue.length) {
      const slug = queue.shift();
      running++;
      (async () => {
        let url = await cached(slug);
        if (url === null) {
          try {
            const res = await fetch(`/companies/${encodeURIComponent(slug)}`, { credentials: "omit" });
            url = res.ok ? websiteIn(await res.text()) : "";
            if (res.ok) await remember(slug, url);
          } catch (e) { url = ""; }
        } else {
          known.set(slug, url);
        }
        finish(slug, url || "");
      })().finally(() => { running--; pump(); });
    }
  }

  // ---------- The pill ----------

  const style = document.createElement("style");
  style.textContent = `
    .snag-sg-site {
      position: absolute; top: 10px; right: 10px; z-index: 5;
      display: inline-flex; align-items: center; gap: 5px;
      max-width: calc(100% - 20px); box-sizing: border-box;
      padding: 5px 10px 5px 8px; border-radius: 999px;
      background: rgba(255,255,255,.82); color: #111;
      -webkit-backdrop-filter: blur(10px) saturate(1.4); backdrop-filter: blur(10px) saturate(1.4);
      box-shadow: 0 1px 2px rgba(0,0,0,.12), 0 4px 14px rgba(0,0,0,.12);
      font: 500 12px/1.2 -apple-system, "Inter", system-ui, sans-serif; letter-spacing: -0.01em;
      cursor: pointer; white-space: nowrap; user-select: none;
      opacity: .92; transform: translateY(0);
      transition: opacity .15s ease, background .15s ease, transform .15s ease;
    }
    .snag-sg-site:hover { opacity: 1; background: #fff; transform: translateY(-1px); }
    .snag-sg-site span { overflow: hidden; text-overflow: ellipsis; }
    .snag-sg-site svg { flex: none; }
  `;
  document.documentElement.appendChild(style);

  const domainOf = (url) => {
    try { return new URL(url).hostname.replace(/^www\./, ""); } catch (e) { return ""; }
  };

  function arrow() {
    const ns = "http://www.w3.org/2000/svg";
    const s = document.createElementNS(ns, "svg");
    s.setAttribute("width", "11"); s.setAttribute("height", "11"); s.setAttribute("viewBox", "0 0 12 12");
    s.setAttribute("aria-hidden", "true");
    const p = document.createElementNS(ns, "path");
    p.setAttribute("d", "M3.5 8.5l5-5M4.5 3.5h4v4");
    p.setAttribute("fill", "none"); p.setAttribute("stroke", "currentColor");
    p.setAttribute("stroke-width", "1.5"); p.setAttribute("stroke-linecap", "round"); p.setAttribute("stroke-linejoin", "round");
    s.appendChild(p);
    return s;
  }

  // The card's picture box, so the pill sits on the picture, not the text.
  function pictureBox(card) {
    const img = card.querySelector("img");
    const box = img ? img.parentElement : card;
    if (getComputedStyle(box).position === "static") box.style.position = "relative";
    return box;
  }

  function addPill(card, url) {
    if (!url || card.querySelector(".snag-sg-site")) return;
    const domain = domainOf(url);
    if (!domain) return;
    const pill = document.createElement("span");
    pill.className = "snag-sg-site";
    pill.setAttribute("role", "link");
    pill.tabIndex = 0;
    pill.title = `Open ${url}`;
    const label = document.createElement("span");
    label.textContent = domain;
    pill.append(arrow(), label);

    // The pill sits inside the card's link: stop the card opening the profile.
    const open = (e) => {
      e.preventDefault();
      e.stopPropagation();
      e.stopImmediatePropagation();
      window.open(url, "_blank", "noopener");
    };
    for (const type of ["pointerdown", "mousedown", "mouseup", "touchstart"]) {
      pill.addEventListener(type, (e) => { e.stopPropagation(); e.stopImmediatePropagation(); }, true);
    }
    pill.addEventListener("click", open, true);
    pill.addEventListener("auxclick", open, true);
    pill.addEventListener("keydown", (e) => { if (e.key === "Enter" || e.key === " ") open(e); });
    pictureBox(card).appendChild(pill);
  }

  // ---------- Cards coming into view ----------

  const seen = new WeakSet();
  const io = new IntersectionObserver((entries) => {
    for (const en of entries) {
      if (!en.isIntersecting) continue;
      io.unobserve(en.target);
      const card = en.target;
      const slug = slugOf(card);
      if (slug) lookup(slug).then((url) => addPill(card, url));
    }
  }, { rootMargin: "600px 0px" });

  function scan() {
    // On a company's own page, the link to itself isn't a card.
    const here = (location.pathname.match(/\/companies\/([^/?#]+)/) || [])[1];
    for (const card of document.querySelectorAll(CARD)) {
      if (seen.has(card)) continue;
      seen.add(card);
      const slug = slugOf(card);
      if (!slug || slug === here || !card.querySelector("img")) continue;
      io.observe(card);
    }
  }

  let queued = false;
  new MutationObserver(() => {
    if (queued) return;
    queued = true;
    requestAnimationFrame(() => { queued = false; scan(); });
  }).observe(document.documentElement, { childList: true, subtree: true });
  scan();
})();
