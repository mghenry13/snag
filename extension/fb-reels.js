// Snag on Facebook's reels viewer (facebook.com/reel/…): a Snag button under
// Share in each reel's column, made from a copy of Share so it looks like one
// of Facebook's. It saves the reel's HD MP4 with its link, author, caption
// and sound, from what fb-intercept.js read out of Facebook's own data. With
// no file in the data, the app fetches the reel by its link (yt-dlp).
// Facebook moves between the feed and the viewer without loading a page, so
// this runs on all of facebook.com and looks at the address each time.
(() => {
  if (window.__snagFbReels || location.pathname.startsWith("/ads/library")) return;
  window.__snagFbReels = true;

  const reels = new Map(); // video id -> reel
  window.addEventListener("message", (e) => {
    if (e.source !== window || !e.data || !e.data.__snagFbReels) return;
    for (const r of e.data.__snagFbReels) reels.set(r.id, r);
  });
  window.postMessage({ __snagFbReplay: true }, "*");

  const GOLD = "#e3ba5c";
  // "Share", or "Share, 92 shares"; not the "Shared with Public" by the name.
  const SHARE = '[role="button"][aria-label="Share"], [role="button"][aria-label^="Share,"]';
  const inViewer = () => /^\/reel\//.test(location.pathname);
  const idInPath = () => (location.pathname.match(/^\/reel\/(\d+)/) || [])[1] || null;
  const norm = (s) => (s || "").replace(/\s+/g, " ").trim();

  // The reel a button belongs to: the player level with it. The next reel is
  // already on the page below, with its own column.
  function reelBeside(el) {
    const r = el.getBoundingClientRect();
    if (!r.height) return null;
    const y = (r.top + r.bottom) / 2;
    for (const p of document.querySelectorAll("[data-video-id]")) {
      const b = p.getBoundingClientRect();
      if (b.height > 200 && b.top <= y && y <= b.bottom) return p.dataset.videoId;
    }
    return null;
  }

  function accountOf(r) {
    if (!r || !r.author) return null;
    let handle = "";
    try {
      const u = new URL(r.authorUrl);
      handle = u.searchParams.get("id") || u.pathname.split("/").filter(Boolean).pop() || "";
    } catch (e) {}
    return { platform: "facebook", handle: handle || r.author, name: r.author,
             url: r.authorUrl || null, avatar: r.authorPic || "" };
  }

  // "Artist · Song", or "Someone · Original audio".
  function soundOf(r) {
    const parts = norm(r && r.track).split(" · ");
    const title = parts.pop();
    if (!title) return null;
    return { platform: "facebook", title, artist: parts.join(" · "),
             original: /^original (audio|sound)/i.test(title) };
  }

  async function save(id) {
    const r = reels.get(id);
    const link = `https://www.facebook.com/reel/${id}`;
    const who = r && r.author ? `— ${r.author}${r.authorUrl ? ` (${r.authorUrl})` : ""}` : "";
    // Nothing known about it: let the app write the note from its own fetch.
    const note = r && (r.text || who) ? [r.text, who, link].filter(Boolean).join("\n\n") : undefined;
    const meta = { pageURL: link, note, account: accountOf(r), sound: soundOf(r) };
    if (r && r.video) {
      const text = norm(r.text).slice(0, 60);
      const name = [r.author || "Facebook", text].filter(Boolean).join(" — ");
      const reply = await chrome.runtime.sendMessage({
        type: "save-remote", ...meta, items: [{ url: r.video, ext: "mp4", name }],
      });
      if (reply && reply.ok) return reply;
      // The file's address is signed and expires; the link does not.
    }
    return chrome.runtime.sendMessage({ type: "save-url", url: link, ...meta });
  }

  function addButton(share) {
    // The unit Facebook repeats down the column.
    let unit = share;
    while (unit.parentElement && unit.parentElement.children.length === 1) unit = unit.parentElement;
    const column = unit.parentElement;
    // Checked every scan, not flagged once: a re-render can drop the copy.
    if (!column || column.querySelector(":scope > [data-snag]")) return;
    if (!reelBeside(share)) return;

    const copy = unit.cloneNode(true);
    copy.setAttribute("data-snag", "");
    const btn = copy.matches(SHARE) ? copy : copy.querySelector(SHARE);
    for (const el of [copy, ...copy.querySelectorAll("*")]) {
      for (const a of ["id", "aria-label", "aria-labelledby", "aria-describedby"]) el.removeAttribute(a);
    }
    btn.setAttribute("aria-label", "Save to Snag");
    btn.title = "Save to Snag";
    const svg = copy.querySelector("svg");
    if (svg) {
      svg.outerHTML = '<svg width="24" height="24" viewBox="0 0 24 24" aria-hidden="true">' +
        `<text x="12" y="20" text-anchor="middle" font-family="Georgia, 'Times New Roman', serif" ` +
        `font-weight="700" font-size="23" fill="${GOLD}">S</text></svg>`;
    }
    // Share's count becomes the label. A reel nobody shared has no count, so
    // one goes under the icon, in the colour of the column's other counts.
    let label = [...copy.querySelectorAll("span")].filter((s) => !s.children.length && s.textContent.trim()).pop();
    if (!label) {
      label = document.createElement("span");
      const count = [...column.querySelectorAll("span")].find((s) => !s.children.length && s.textContent.trim());
      const like = getComputedStyle(count || share);
      label.style.cssText = "display:block;text-align:center;cursor:pointer";
      label.style.font = count ? like.font : "600 12px -apple-system, system-ui, sans-serif";
      label.dataset.base = like.color;
      copy.appendChild(label);
    }
    label.style.whiteSpace = "nowrap";
    let timer;
    const show = (text, color) => {
      label.textContent = text;
      label.style.color = color || label.dataset.base || "";
      clearTimeout(timer);
      if (text !== "Snag" && text !== "Saving…") timer = setTimeout(() => show("Snag"), 1900);
    };
    show("Snag");

    let busy = false;
    const go = async (e) => {
      e.preventDefault();
      e.stopPropagation();
      if (busy) return;
      const id = reelBeside(copy) || idInPath();
      if (!id) { show("No reel", "#e41e3f"); return; }
      busy = true;
      show("Saving…");
      try {
        const reply = await save(id);
        if (!reply || !reply.ok) show("Failed", "#e41e3f");
        else show(reply.duplicate ? "Saved" : "Saved ✓", GOLD);
      } catch (err) {
        show("Failed", "#e41e3f");
      }
      busy = false;
    };
    copy.addEventListener("click", go, true);
    btn.addEventListener("keydown", (e) => { if (e.key === "Enter" || e.key === " ") go(e); }, true);
    unit.after(copy);
  }

  function scan() {
    if (!inViewer()) return;
    for (const share of document.querySelectorAll(SHARE)) addButton(share);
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
