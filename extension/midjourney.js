// Snag on Midjourney. A Snag button inside Midjourney's own button rows,
// built from the classes of the buttons beside it so it looks like one of
// them:
//  - grids (Create, Organize, Explore): a round S in each image's hover row,
//    just left of the heart;
//  - an image's own view (/jobs/<id>?index=N): an S at the start of the top
//    button row, before the folder, Download, Trash and Like.
// Midjourney's classes are utility classes that change; the rows are found
// by their buttons' titles ("Like image", "Download image").
//
// A click saves the full-size original (cdn.midjourney.com/<job>/0_<n>.png),
// named after the prompt, with a note carrying the job's page. If the PNG
// can't be fetched, the WebP copy is tried.
(() => {
  if (window.__snagMidjourney || window.top !== window) return;
  window.__snagMidjourney = true;

  const JOB_RE = /\/jobs\/([0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})/i;

  // { id, index } from a job link or the page address.
  function jobOf(href) {
    try {
      const u = new URL(href, location.href);
      const m = u.pathname.match(JOB_RE);
      if (!m) return null;
      return { id: m[1].toLowerCase(), index: parseInt(u.searchParams.get("index") || "0", 10) || 0 };
    } catch (e) { return null; }
  }

  // A job from a CDN picture address: cdn.midjourney.com/<id>/0_<n>_….
  function jobOfImage(img) {
    const src = (img && (img.currentSrc || img.src)) || "";
    const m = src.match(/cdn\.midjourney\.com\/([0-9a-f-]{36})\/0_(\d+)/i);
    return m ? { id: m[1].toLowerCase(), index: parseInt(m[2], 10) } : null;
  }

  // ---------- Saving ----------

  async function save(job, prompt, ui) {
    ui("busy");
    const page = `https://www.midjourney.com/jobs/${job.id}?index=${job.index}`;
    const text = (prompt || "").replace(/\s+/g, " ").trim();
    const name = (text ? text.charAt(0).toUpperCase() + text.slice(1) : "Midjourney image").slice(0, 140);
    const note = [text, `Midjourney: ${page}`].filter(Boolean).join("\n");
    const base = `https://cdn.midjourney.com/${job.id}/0_${job.index}`;
    try {
      const reply = await chrome.runtime.sendMessage({
        type: "save-remote", pageURL: page, note, account: null,
        items: [{ url: base + ".png", fallbackURL: base + ".webp", ext: "png", name }],
      });
      if (!reply || !reply.ok) { ui("fail", "Snag could not save it"); return; }
      ui("ok", reply.duplicate ? "Already in Snag" : `Saved${reply.folderName ? " to " + reply.folderName : ""}`);
    } catch (e) {
      ui("fail", "Snag could not save it");
    }
  }

  // ---------- Icons ----------
  // Built node by node: no HTML strings. They draw in the button's own
  // text colour, like Midjourney's icons.

  function svg(size) {
    const s = document.createElementNS("http://www.w3.org/2000/svg", "svg");
    s.setAttribute("width", size);
    s.setAttribute("height", size);
    s.setAttribute("viewBox", "0 0 24 24");
    s.setAttribute("aria-hidden", "true");
    s.style.display = "block";
    s.style.flex = "none";
    return s;
  }

  function sIcon(size) {
    const s = svg(size);
    const t = document.createElementNS("http://www.w3.org/2000/svg", "text");
    t.setAttribute("x", "12");
    t.setAttribute("y", "18.5");
    t.setAttribute("text-anchor", "middle");
    t.setAttribute("font-family", "Georgia, 'Times New Roman', serif");
    t.setAttribute("font-weight", "700");
    t.setAttribute("font-size", "20");
    t.setAttribute("fill", "currentColor");
    t.textContent = "S";
    s.appendChild(t);
    return s;
  }

  function markIcon(size, ok) {
    const s = svg(size);
    const p = document.createElementNS("http://www.w3.org/2000/svg", "path");
    p.setAttribute("d", ok ? "M5 12.5l4.5 4.5L19 7.5" : "M6.5 6.5l11 11M17.5 6.5l-11 11");
    p.setAttribute("fill", "none");
    p.setAttribute("stroke", ok ? "#17b26a" : "#f04438");
    p.setAttribute("stroke-width", "2.6");
    p.setAttribute("stroke-linecap", "round");
    p.setAttribute("stroke-linejoin", "round");
    s.appendChild(p);
    return s;
  }

  function dotsIcon(size) {
    const s = svg(size);
    for (const x of [6, 12, 18]) {
      const c = document.createElementNS("http://www.w3.org/2000/svg", "circle");
      c.setAttribute("cx", x);
      c.setAttribute("cy", "12");
      c.setAttribute("r", "1.8");
      c.setAttribute("fill", "currentColor");
      s.appendChild(c);
    }
    return s;
  }

  // Save state per image, so a row Midjourney redraws (the hover row comes
  // and goes) shows the saved tick instead of starting over.
  const states = new Map();   // "<id>/<n>" -> { state, tip, until }

  function makeButton(model, size, key, onClick) {
    const btn = document.createElement("button");
    btn.type = "button";
    btn.className = (model ? model.className : "") + " snag-mj-btn";
    btn.style.cursor = "pointer";
    const ui = (state, tip) => {
      if (state === "ok" || state === "fail") states.set(key, { state, tip, until: Date.now() + 2200 });
      else if (state === "busy") states.set(key, { state, tip, until: Infinity });
      else states.delete(key);
      const icon = state === "busy" ? dotsIcon(size) : state === "idle" ? sIcon(size) : markIcon(size, state === "ok");
      btn.replaceChildren(icon);
      btn.title = tip || "Save to Snag";
      btn.setAttribute("aria-label", tip || "Save to Snag");
      clearTimeout(btn.__snagT);
      if (state === "ok" || state === "fail") btn.__snagT = setTimeout(() => ui("idle"), 2200);
    };
    const prior = states.get(key);
    if (prior && prior.until > Date.now()) {
      ui(prior.state, prior.tip);
      if (prior.until !== Infinity) {
        clearTimeout(btn.__snagT);
        btn.__snagT = setTimeout(() => ui("idle"), prior.until - Date.now());
      }
    } else {
      ui("idle");
    }
    // The tile's link and Midjourney's own handlers sit around it: take the
    // click in the capture phase before they can.
    for (const type of ["pointerdown", "mousedown", "mouseup", "click"]) {
      btn.addEventListener(type, (e) => {
        e.preventDefault();
        e.stopPropagation();
        e.stopImmediatePropagation();
        if (type !== "click") return;
        const s = states.get(key);
        if (s && s.state === "busy") return;
        onClick(ui);
      }, true);
    }
    return btn;
  }

  const isLike = (el) => /^(un)?like image/i.test(el.getAttribute("title") || "");
  const isDownload = (el) => /^download image/i.test(el.getAttribute("title") || "");

  // ---------- Grid tiles ----------
  // Each tile is a box holding the job link and, while hovered, a row with
  // Trash (left) and Like (pushed right by its ml-auto).

  function addTileButton(like) {
    const row = like.parentElement;
    if (!row || row.querySelector(".snag-mj-btn")) return;
    let tile = row.parentElement;
    while (tile && !tile.querySelector('a[href*="/jobs/"]')) tile = tile.parentElement;
    if (!tile) return;
    const link = tile.querySelector('a[href*="/jobs/"]');
    const img = link.querySelector("img") || tile.querySelector("img");
    const job = jobOfImage(img) || jobOf(link.getAttribute("href"));
    if (!job) return;
    const prompt = link.getAttribute("aria-label") || (img && img.alt) || "";
    const btn = makeButton(like, 18, `${job.id}/${job.index}`, (ui) => save(job, prompt, ui));
    // [Trash] ……… [S][♥]: ours takes the push to the right (it has Like's
    // ml-auto); Like sits right beside it.
    like.style.marginLeft = "0";
    row.insertBefore(btn, like);
  }

  // ---------- An image's own view ----------

  // The job's prompt: a grid link to the same job carries it as its label;
  // opened straight from an address, the detail panel's prompt text (the
  // one on screen: the grid behind the view keeps its own, off to the side).
  function promptOf(job) {
    for (const a of document.querySelectorAll('a[href*="/jobs/"][aria-label]')) {
      const j = jobOf(a.getAttribute("href"));
      if (j && j.id === job.id) return a.getAttribute("aria-label");
    }
    for (const box of document.querySelectorAll('[class*="group/promptText"]')) {
      const r = box.getBoundingClientRect();
      if (!r.width || r.left >= innerWidth || r.top < 0 || r.top >= innerHeight) continue;
      const text = box.querySelector(".break-words") || box;
      // A badge ("Variation", "Upscale", …) can sit in front of the words.
      return (text.textContent || "").replace(/^\s*(variation|upscale[a-z]*|remix|pan|zoom|reframe|retexture|edit|video)(?=[a-z])/i, "");
    }
    return "";
  }

  function addHeaderButton() {
    const job = jobOf(location.href);
    if (!job) return;
    // The top bar's Download (grid tiles don't have one).
    const download = [...document.querySelectorAll("button")].find(isDownload);
    if (!download) return;
    const row = download.parentElement;
    if (!row || row.querySelector(".snag-mj-btn")) return;
    const key = `${job.id}/${job.index}`;
    const btn = makeButton(download, 18, key, (ui) => {
      // The index changes as you arrow through a job's images: read it at
      // click time.
      const now = jobOf(location.href) || job;
      save(now, promptOf(now), ui);
    });
    btn.dataset.snagKey = key;
    row.insertBefore(btn, row.firstElementChild);
  }

  // The header button stays when you arrow to another image of the job:
  // drop it so the next scan makes one for the image now shown.
  function dropStaleHeader() {
    const job = jobOf(location.href);
    for (const b of document.querySelectorAll(".snag-mj-btn[data-snag-key]")) {
      if (!job || b.dataset.snagKey !== `${job.id}/${job.index}`) b.remove();
    }
  }

  // ---------- Watching the page ----------

  function scan() {
    dropStaleHeader();
    addHeaderButton();
    for (const like of document.querySelectorAll("button[title]")) {
      if (!isLike(like)) continue;
      // The view's own Like shares a row with Download: that's the header.
      if ([...like.parentElement.children].some(isDownload)) continue;
      addTileButton(like);
    }
  }

  let queued = false;
  new MutationObserver(() => {
    if (queued) return;
    queued = true;
    requestAnimationFrame(() => { queued = false; scan(); });
  }).observe(document.documentElement, { childList: true, subtree: true });
  setInterval(scan, 1500);
  scan();
})();
