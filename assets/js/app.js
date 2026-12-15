/* Nucleipedia — client-side search & filter over /search.json */
(function () {
  "use strict";

  const PAGE_SIZE = 100;
  const DEFAULT_SORT = "added-desc";
  const SORT_FIELDS = {
    "added-desc": ["added_at", -1],
    "added-asc": ["added_at", 1],
  };
  const SEV_ORDER = ["critical", "high", "medium", "low", "info", "unknown"];
  const SEV_CLASS = {
    critical: "sev-critical", high: "sev-high", medium: "sev-medium",
    low: "sev-low", info: "sev-info",
  };

  const els = {
    q: document.getElementById("q"),
    severity: document.getElementById("severity"),
    tag: document.getElementById("tag"),
    type: document.getElementById("type"),
    sort: document.getElementById("sort"),
    stats: document.getElementById("stats"),
    results: document.getElementById("results"),
    more: document.getElementById("more"),
    empty: document.getElementById("empty"),
  };

  let all = [];
  let filtered = [];
  let shown = 0;

  const esc = (s) => String(s).replace(/[&<>"']/g, (c) =>
    ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]));

  const fmtDate = (iso) => iso.slice(0, 10);

  const debounce = (fn, ms) => {
    let t; return (...a) => { clearTimeout(t); t = setTimeout(() => fn(...a), ms); };
  };

  /* ---------- filtering ---------- */

  function applyFilters() {
    const terms = els.q.value.trim().toLowerCase().split(/\s+/).filter(Boolean);
    const sev = els.severity.value, tag = els.tag.value, type = els.type.value;

    filtered = all.filter((t) =>
      (!sev  || t.severity.includes(sev)) &&
      (!tag  || t.tags.includes(tag)) &&
      (!type || t.types.includes(type)) &&
      (!terms.length || terms.every((term) => t._h.includes(term)))
    );
    const [field, direction] = SORT_FIELDS[els.sort.value] || SORT_FIELDS[DEFAULT_SORT];
    filtered.sort((a, b) => {
      const dateOrder = a[field].localeCompare(b[field]);
      return dateOrder ? direction * dateOrder : a.path.localeCompare(b.path);
    });

    shown = 0;
    els.results.innerHTML = "";
    renderMore();
    updateStats();
    syncUrl();
  }

  /* ---------- rendering ---------- */

  function itemHTML(t) {
    const badges = t.severity
      .map((s) => `<span class="badge ${SEV_CLASS[s] || ""}">${esc(s)}</span>`)
      .join("");
    const tags = t.tags.slice(0, 12)
      .map((g) => `<button class="chip" data-tag="${esc(g)}">${esc(g)}</button>`)
      .join("");
    const refs = t.refs.length
      ? ` · <a href="${esc(t.refs[0])}" target="_blank" rel="noopener">ref</a>` : "";
    const released = t.added_at ? ` · Released ${esc(fmtDate(t.added_at))}` : "";
    return `<li class="item">
      <div class="line1">
        <a href="${esc(t.url)}" target="_blank" rel="noopener" title="${esc(t.path)}">${esc(t.id)}</a>
        ${badges}
      </div>
      ${t.name ? `<div class="name">${esc(t.name)}</div>` : ""}
      <div class="meta">${esc(t.author)}${t.types.length ? " · " + esc(t.types.join(", ")) : ""}${refs}${released}</div>
      ${t.desc ? `<div class="desc">${esc(t.desc)}</div>` : ""}
      ${tags ? `<div class="tags">${tags}</div>` : ""}
    </li>`;
  }

  function renderMore() {
    const next = filtered.slice(shown, shown + PAGE_SIZE);
    els.results.insertAdjacentHTML("beforeend", next.map(itemHTML).join(""));
    shown += next.length;
    els.more.hidden = shown >= filtered.length;
    els.empty.hidden = filtered.length > 0;
  }

  function updateStats() {
    els.stats.textContent =
      `${filtered.length.toLocaleString()} / ${all.length.toLocaleString()} templates`;
  }

  /* ---------- controls ---------- */

  function fillSelect(sel, entries) {
    for (const [value, count] of entries) {
      const opt = document.createElement("option");
      opt.value = value;
      opt.textContent = `${value} (${count.toLocaleString()})`;
      sel.appendChild(opt);
    }
  }

  function buildControls() {
    const sevCount = {}, tagCount = {}, typeCount = {};
    for (const t of all) {
      t.severity.forEach((s) => (sevCount[s] = (sevCount[s] || 0) + 1));
      t.tags.forEach((g) => (tagCount[g] = (tagCount[g] || 0) + 1));
      t.types.forEach((k) => (typeCount[k] = (typeCount[k] || 0) + 1));
    }
    fillSelect(els.severity, SEV_ORDER.filter((s) => sevCount[s]).map((s) => [s, sevCount[s]]));
    fillSelect(els.tag, Object.entries(tagCount).sort((a, b) => b[1] - a[1]).slice(0, 80));
    fillSelect(els.type, Object.entries(typeCount).sort());
  }

  function syncUrl() {
    const p = new URLSearchParams();
    if (els.q.value) p.set("q", els.q.value);
    if (els.severity.value) p.set("severity", els.severity.value);
    if (els.tag.value) p.set("tag", els.tag.value);
    if (els.type.value) p.set("type", els.type.value);
    if (els.sort.value !== DEFAULT_SORT) p.set("sort", els.sort.value);
    const qs = p.toString();
    history.replaceState(null, "", location.pathname + (qs ? "?" + qs : ""));
  }

  /* ---------- events ---------- */

  els.q.addEventListener("input", debounce(applyFilters, 150));
  [els.severity, els.tag, els.type, els.sort].forEach((sel) =>
    sel.addEventListener("change", applyFilters));
  els.more.addEventListener("click", renderMore);

  els.results.addEventListener("click", (e) => {
    const chip = e.target.closest(".chip");
    if (!chip) return;
    els.tag.value = chip.dataset.tag;
    applyFilters();
    els.q.scrollIntoView({ block: "nearest" });
  });

  /* ---------- boot ---------- */

  fetch(window.BASE + "/search.json")
    .then((r) => { if (!r.ok) throw new Error(r.status); return r.json(); })
    .then((data) => {
      all = (data.templates || []).map((t) => {
        t._h = [t.id, t.name, t.author, t.tags.join(" "),
                 t.severity.join(" "), t.types.join(" "), t.desc]
               .join(" ").toLowerCase();
        return t;
      });
      buildControls();

      // prefill filters and sorting from the URL
      const p = new URLSearchParams(location.search);
      els.q.value = p.get("q") || "";
      els.severity.value = p.get("severity") || "";
      els.tag.value = p.get("tag") || "";
      els.type.value = p.get("type") || "";
      const sort = p.get("sort");
      els.sort.value = Object.hasOwn(SORT_FIELDS, sort) ? sort : DEFAULT_SORT;

      applyFilters();
    })
    .catch((err) => { els.stats.textContent = "Failed to load index: " + err; });
})();
