/* Nucleipedia — client-side search & filter over /search.json */
(function () {
  "use strict";

  const PAGE_SIZE = 100;
  const DEFAULT_SORT = "added-desc";
  const SORT_DIRECTIONS = { "added-desc": -1, "added-asc": 1 };
  const SEV_ORDER = ["critical", "high", "medium", "low", "info", "unknown"];
  const SEV_CLASS = {
    critical: "sev-critical", high: "sev-high", medium: "sev-medium",
    low: "sev-low", info: "sev-info",
  };
  // Select value matching templates whose first_release is still unset.
  const NO_RELEASE = "none";

  const els = {
    q: document.getElementById("q"),
    severity: document.getElementById("severity"),
    tag: document.getElementById("tag"),
    type: document.getElementById("type"),
    release: document.getElementById("release"),
    sort: document.getElementById("sort"),
    stats: document.getElementById("stats"),
    summary: document.getElementById("summary"),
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
    const rel = els.release.value;

    filtered = all.filter((t) =>
      (!sev || t.severity.includes(sev)) &&
      (!tag || t.tags.includes(tag)) &&
      (!type || t.types.includes(type)) &&
      (!rel || (t.first_release || NO_RELEASE) === rel) &&
      (!terms.length || terms.every((term) => t._h.includes(term)))
    );
    const direction = SORT_DIRECTIONS[els.sort.value] ?? SORT_DIRECTIONS[DEFAULT_SORT];
    filtered.sort((a, b) => {
      const dateOrder = a.added_at.localeCompare(b.added_at);
      return dateOrder ? direction * dateOrder : a.path.localeCompare(b.path);
    });

    shown = 0;
    els.results.innerHTML = "";
    renderMore();
    updateStats();
    syncUrl();
  }

  /* ---------- rendering ---------- */

  const shortDesc = (s) => {
    const chars = Array.from(s); // code points, not UTF-16 units: never split a surrogate pair
    return chars.length > 240 ? chars.slice(0, 240).join("").trimEnd() + "…" : s;
  };

  const anchor = (href, label, attrs = "") =>
    `<a href="${esc(href)}" target="_blank" rel="noopener"${attrs}>${esc(label)}</a>`;
  const chip = (g) => {
    const e = esc(g);
    return `<button class="chip" data-tag="${e}">${e}</button>`;
  };
  const refLink = (r) =>
    /^https?:\/\//i.test(r) ? anchor(r, r) : esc(r);
  const row = (label, content) => content
    ? `<div class="detail-row"><span class="detail-label">${label}</span>${content}</div>` : "";
  const textRow = (label, value) => value ? row(label, `<span>${esc(value)}</span>`) : "";
  const yamlRow = (label, value) => value ? row(label, `<pre class="yaml">${esc(value)}</pre>`) : "";
  const kvRows = (obj, label) => {
    const rows = Object.entries(obj || {}).map(([k, v]) =>
      `<div class="kv-row"><span class="kv-key">${esc(k)}</span><span class="kv-val">${Array.isArray(v) ? esc(v.join(", ")) : esc(v)
      }</span></div>`).join("");
    return row(label, rows ? `<div class="kv">${rows}</div>` : "");
  };

  function itemHTML(t) {
    const badges = t.severity
      .map((s) => `<span class="badge ${SEV_CLASS[s] || ""}">${esc(s)}</span>`)
      .join("");
    const chips = t.tags.map(chip);
    const tags = chips.slice(0, 12).join("");
    const overflowTags = chips.slice(12).join("");
    const released = t.added_at ? ` · Released ${esc(fmtDate(t.added_at))}` : "";
    const firstRelease = t.first_release && t.first_release_url
      ? ` (${anchor(t.first_release_url, t.first_release)})`
      : "";
    const selfContained = t["self-contained"] == null
      ? "" : `<span>${t["self-contained"] ? "yes" : "no"}</span>`;
    return `<li class="item">
      <div class="line1">
        <button class="toggle" aria-expanded="false" title="${esc(t.path)}">
          <span class="chevron" aria-hidden="true">&#9656;</span>${esc(t.id)}
        </button>
        ${badges}
      </div>
      ${t.name ? `<div class="name">${esc(t.name)}</div>` : ""}
      <div class="meta">${esc(t.author)}${t.types.length ? " · " + esc(t.types.join(", ")) : ""}${released}${firstRelease}</div>
      ${t.desc ? `<div class="desc" title="${esc(t.desc)}">${esc(shortDesc(t.desc))}</div>` : ""}
      ${tags ? `<div class="tags">${tags}</div>` : ""}
      <div class="details">
        ${textRow("Description", t.desc)}
        ${textRow("Impact", t.impact)}
        ${textRow("Remediation", t.remediation)}
        ${row("Tags", overflowTags ? `<span class="tags">${overflowTags}</span>` : "")}
        ${row("References", t.refs.length ? `<span>${t.refs.map(refLink).join("<br>")}</span>` : "")}
        ${kvRows(t.classification, "Classification")}
        ${kvRows(t.metadata, "Metadata")}
        ${row("Self-contained", selfContained)}
        ${yamlRow("Template settings", t["top-level"])}
        ${yamlRow("Request blocks", t["request-blocks"])}
        ${anchor(t.url, "View on GitHub", ' class="gh-btn"')}
      </div>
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

  // Index-wide summary row: total templates, those first shipped in the
  // newest release, and those committed since (no release tag yet). The
  // release figures come from buildControls' single counting pass.
  function updateSummary(data, releaseStats) {
    const parts = [`${all.length.toLocaleString()} templates total`];
    if (data.latest_release && data.latest_release_url) {
      const released = releaseStats.releaseCount[data.latest_release] || 0;
      parts.push(`${released.toLocaleString()} added in ${anchor(data.latest_release_url, data.latest_release)}`);
    }
    parts.push(`${releaseStats.unreleased.toLocaleString()} unreleased`);
    els.summary.innerHTML = parts.join(" · ");
    els.summary.hidden = false;
  }

  /* ---------- controls ---------- */

  // Entries are [value, count] or [value, count, label] when the label
  // differs from the value (e.g. the unreleased bucket).
  function fillSelect(sel, entries) {
    for (const [value, count, label = value] of entries) {
      const opt = document.createElement("option");
      opt.value = value;
      opt.textContent = `${label} (${count.toLocaleString()})`;
      sel.appendChild(opt);
    }
  }

  function buildControls(data) {
    const sevCount = {}, tagCount = {}, typeCount = {}, releaseCount = {};
    let unreleased = 0;
    for (const t of all) {
      t.severity.forEach((s) => (sevCount[s] = (sevCount[s] || 0) + 1));
      t.tags.forEach((g) => (tagCount[g] = (tagCount[g] || 0) + 1));
      t.types.forEach((k) => (typeCount[k] = (typeCount[k] || 0) + 1));
      if (t.first_release) releaseCount[t.first_release] = (releaseCount[t.first_release] || 0) + 1;
      else unreleased++;
    }
    fillSelect(els.severity, SEV_ORDER.filter((s) => sevCount[s]).map((s) => [s, sevCount[s]]));
    fillSelect(els.tag, Object.entries(tagCount).sort((a, b) => b[1] - a[1]).slice(0, 80));
    fillSelect(els.type, Object.entries(typeCount).sort());
    // Release options: the unreleased bucket first (templates committed
    // after the newest tag), then every shipped release in the builder's
    // newest-first order, counted by the pass above. The "All releases"
    // option ships in the HTML. The bucket appears only while templates
    // exist outside every tag; a fully-released index has nothing to
    // filter there.
    fillSelect(els.release, [
      ...(unreleased ? [[NO_RELEASE, unreleased, "Unreleased"]] : []),
      ...(data.releases || []).map((tag) => [tag, releaseCount[tag]]),
    ]);
    return { releaseCount, unreleased };
  }

  function syncUrl() {
    const p = new URLSearchParams();
    if (els.q.value) p.set("q", els.q.value);
    if (els.severity.value) p.set("severity", els.severity.value);
    if (els.tag.value) p.set("tag", els.tag.value);
    if (els.type.value) p.set("type", els.type.value);
    if (els.release.value) p.set("release", els.release.value);
    if (els.sort.value !== DEFAULT_SORT) p.set("sort", els.sort.value);
    const qs = p.toString();
    history.replaceState(null, "", location.pathname + (qs ? "?" + qs : ""));
  }

  /* ---------- events ---------- */

  els.q.addEventListener("input", debounce(applyFilters, 150));
  [els.severity, els.tag, els.type, els.release, els.sort].forEach((sel) =>
    sel.addEventListener("change", applyFilters));
  els.more.addEventListener("click", renderMore);

  els.results.addEventListener("click", (e) => {
    const chipBtn = e.target.closest(".chip");
    if (chipBtn) {
      els.tag.value = chipBtn.dataset.tag;
      applyFilters();
      els.q.scrollIntoView({ block: "nearest" });
      return;
    }
    const toggle = e.target.closest(".toggle");
    if (!toggle) return;
    const expanded = toggle.getAttribute("aria-expanded") !== "true";
    toggle.setAttribute("aria-expanded", String(expanded));
    toggle.closest(".item").classList.toggle("expanded", expanded);
  });

  /* ---------- boot ---------- */

  fetch(window.BASE + "/search.json")
    .then((r) => { if (!r.ok) throw new Error(r.status); return r.json(); })
    .then((data) => {
      all = (data.templates || []).map((t) => {
        t._h = [t.id, t.name, t.author, t.tags.join(" "), t.severity.join(" "),
        t.types.join(" "), t.desc, t.impact, t.remediation,
        Object.values(t.classification || {}).join(" "),
        Object.values(t.metadata || {}).join(" "),
        t.refs.join(" "), t.first_release || ""]
          .join(" ").toLowerCase();
        return t;
      });
      const releaseStats = buildControls(data);
      updateSummary(data, releaseStats);

      // prefill filters and sorting from the URL
      const p = new URLSearchParams(location.search);
      els.q.value = p.get("q") || "";
      els.severity.value = p.get("severity") || "";
      els.tag.value = p.get("tag") || "";
      els.type.value = p.get("type") || "";
      els.release.value = p.get("release") || "";
      const sort = p.get("sort");
      els.sort.value = Object.hasOwn(SORT_DIRECTIONS, sort) ? sort : DEFAULT_SORT;

      applyFilters();
    })
    .catch((err) => { els.stats.textContent = "Failed to load index: " + err; });
})();
