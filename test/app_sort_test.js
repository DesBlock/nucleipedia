const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const vm = require("node:vm");

const source = fs.readFileSync(path.join(__dirname, "../assets/js/app.js"), "utf8");
const templates = [
  template("old", "2020-01-01T00:00:00Z"),
  template("middle", "2022-01-01T00:00:00Z"),
  template("new", "2024-01-01T00:00:00Z"),
  template("stable", "2021-05-01T00:00:00Z"),
];

class ClassList {
  constructor() {
    this.set = new Set();
  }

  add(name) { this.set.add(name); }
  remove(name) { this.set.delete(name); }
  toggle(name, force) {
    if (force === undefined) force = !this.set.has(name);
    if (force) this.set.add(name); else this.set.delete(name);
    return force;
  }

  contains(name) { return this.set.has(name); }
}

class Element {
  constructor(value = "") {
    this.value = value;
    this.listeners = {};
    this.innerHTML = "";
    this.hidden = false;
    this.classList = new ClassList();
  }

  addEventListener(type, callback) {
    this.listeners[type] = callback;
  }

  appendChild() { }

  insertAdjacentHTML(_position, html) {
    this.innerHTML += html;
  }
}

async function loadApp(search = "", templatesOverride = null) {
  const elements = {
    q: new Element(),
    severity: new Element(),
    tag: new Element(),
    type: new Element(),
    sort: new Element("added-desc"),
    stats: new Element(),
    results: new Element(),
    more: new Element(),
    empty: new Element(),
  };
  const location = { pathname: "/", search };
  const history = {
    replaceState(_state, _title, url) {
      this.url = url;
    },
  };
  const context = {
    URLSearchParams,
    clearTimeout,
    setTimeout,
    location,
    history,
    window: { BASE: "" },
    document: {
      getElementById: (id) => elements[id],
      createElement: () => ({ value: "", textContent: "" }),
    },
    fetch: () => Promise.resolve({
      ok: true,
      json: () => Promise.resolve({ templates: templatesOverride || templates }),
    }),
  };

  vm.runInNewContext(source, context);
  await new Promise((resolve) => setImmediate(resolve));
  return { elements, history };
}

function template(id, addedAt) {
  return {
    id,
    name: id,
    author: "",
    tags: [],
    severity: [],
    types: [],
    refs: [],
    desc: "",
    path: `${id}.yaml`,
    url: `/${id}.yaml`,
    added_at: addedAt,
  };
}

function visibleIds(results) {
  return [...results.innerHTML.matchAll(/<span class="chevron"[^>]*>[^<]*<\/span>([^<]+)<\/button>/g)]
    .map((match) => match[1].trim());
}

(async () => {
  const { elements, history } = await loadApp();
  assert.deepEqual(visibleIds(elements.results), ["new", "middle", "stable", "old"]);

  // Result cards show the release (addition) date only.
  assert.match(elements.results.innerHTML, /Released 2022-01-01</);
  assert.match(elements.results.innerHTML, /Released 2021-05-01</);
  assert.doesNotMatch(elements.results.innerHTML, /updated/);
  // Templates without a first release show no release link.
  assert.doesNotMatch(elements.results.innerHTML, /releases\/tag/);
  // Templates without the flag show no Self-contained row at all.
  assert.doesNotMatch(elements.results.innerHTML, /Self-contained/);

  // A first-release tag renders next to the date as a link to the upstream
  // release, and joins the search haystack.
  const tagged = template("tagged", "2023-03-01T00:00:00Z");
  tagged.first_release = "v8.2.1";
  tagged.first_release_url = "https://github.com/projectdiscovery/nuclei-templates/releases/tag/v8.2.1";
  const taggedApp = await loadApp("", [tagged]);
  const taggedHtml = taggedApp.elements.results.innerHTML;
  assert.match(taggedHtml, /Released 2023-03-01 \(<a href="https:\/\/github\.com\/projectdiscovery\/nuclei-templates\/releases\/tag\/v8\.2\.1" target="_blank" rel="noopener">v8\.2\.1<\/a>\)/);
  const releaseSearch = await loadApp("?q=v8.2.1", [tagged]);
  assert.deepEqual(visibleIds(releaseSearch.elements.results), ["tagged"]);

  elements.sort.value = "added-asc";
  elements.sort.listeners.change();
  assert.deepEqual(visibleIds(elements.results), ["old", "stable", "middle", "new"]);
  assert.match(history.url, /sort=added-asc/);

  // Removed "updated" sort values fall back to the default sorting.
  const restored = await loadApp("?sort=updated-desc");
  assert.equal(restored.elements.sort.value, "added-desc");
  assert.deepEqual(visibleIds(restored.elements.results), ["new", "middle", "stable", "old"]);

  // Expanded cards show full details and a "View on GitHub" button.
  const { elements: expandElements } = await loadApp();
  const results = expandElements.results;
  assert.match(results.innerHTML, /class="details"/);
  assert.match(results.innerHTML, /View on GitHub<\/a>/);

  // Toggle markup: clicking a card title expands its details section.
  const item = new Element();
  const toggle = new Element();
  toggle.attrs = { "aria-expanded": "false" };
  toggle.getAttribute = (name) => toggle.attrs[name] ?? null;
  toggle.setAttribute = (name, value) => { toggle.attrs[name] = String(value); };
  toggle.closest = (selector) => (selector === ".item" ? item : null);

  results.listeners.click({ target: { closest: (selector) => (selector === ".toggle" ? toggle : null) } });

  assert.equal(toggle.getAttribute("aria-expanded"), "true");
  assert.ok(item.classList.contains("expanded"));

  // Clicking the title again collapses the details.
  results.listeners.click({ target: { closest: (selector) => (selector === ".toggle" ? toggle : null) } });
  assert.equal(toggle.getAttribute("aria-expanded"), "false");
  assert.ok(!item.classList.contains("expanded"));

  // Templates carrying impact/remediation/classification/metadata render all
  // of them in the expanded details, plus every reference (no 5-item cap).
  const rich = template("rich", "2023-01-01T00:00:00Z");
  rich.impact = "Remote code execution possible.";
  rich.remediation = "Upgrade to 2.0.";
  rich.classification = { "cvss-score": "9.8", "cve-id": "CVE-2023-0001" };
  rich.metadata = { verified: "true", vendor: "acme" };
  rich.refs = ["https://example.com/1", "https://example.com/2", "https://example.com/3",
    "https://example.com/4", "https://example.com/5", "https://example.com/6"];
  const richApp = await loadApp("", [rich]);
  const richHtml = richApp.elements.results.innerHTML;
  assert.match(richHtml, /Impact<\/span><span>Remote code execution possible\.</);
  assert.match(richHtml, /Remediation<\/span><span>Upgrade to 2\.0\.</);
  assert.match(richHtml, /cvss-score<\/span><span class="kv-val">9\.8</);
  assert.match(richHtml, /cve-id<\/span><span class="kv-val">CVE-2023-0001</);
  assert.match(richHtml, /vendor<\/span><span class="kv-val">acme</);
  assert.equal([...richHtml.matchAll(/href="https:\/\/example\.com\/\d"/g)].length, 6);

  // Non-info top-level fields render: self-contained flag, template
  // settings YAML, and request-block YAML.
  const cfg = template("config-template", "2023-02-01T00:00:00Z");
  cfg["self-contained"] = true;
  cfg["top-level"] = "variables:\n  usernames:\n  - admin\n";
  cfg["request-blocks"] = "http:\n- path:\n  - /{{usernames}}/\n";
  const cfgApp = await loadApp("", [cfg]);
  const cfgHtml = cfgApp.elements.results.innerHTML;
  assert.match(cfgHtml, /Template settings<\/span><pre class="yaml">variables:/);
  assert.match(cfgHtml, /Request blocks<\/span><pre class="yaml">http:/);
  // The Self-contained row shows yes/no whenever the flag is set.
  assert.match(cfgHtml, /Self-contained<\/span><span>yes</);
  cfg["self-contained"] = false;
  const notSelfContained = await loadApp("", [cfg]);
  assert.match(notSelfContained.elements.results.innerHTML, /Self-contained<\/span><span>no</);

  // Detail fields join the search haystack: impact text and classification
  // values (e.g. a cross-referenced CVE id) are findable.
  const searchable = template("searchable", "2023-01-01T00:00:00Z");
  searchable.impact = "Remote code execution possible.";
  searchable.classification = { "cve-id": "CVE-2023-9999" };
  const impactApp = await loadApp("?q=remote+code", [searchable]);
  assert.deepEqual(visibleIds(impactApp.elements.results), ["searchable"]);
  const cveApp = await loadApp("?q=cve-2023-9999", [searchable]);
  assert.deepEqual(visibleIds(cveApp.elements.results), ["searchable"]);

  // Tag chips beyond the 12-chip cap appear in the details Tags row.
  const manyTags = template("many-tags", "2023-01-01T00:00:00Z");
  manyTags.tags = Array.from({ length: 13 }, (_unused, i) => `tag-${i}`);
  const tagsApp = await loadApp("", [manyTags]);
  const tagsHtml = tagsApp.elements.results.innerHTML;
  assert.equal([...tagsHtml.matchAll(/class="chip"/g)].length, 13);
  assert.match(tagsHtml, /Tags<\/span><span class="tags"><button class="chip" data-tag="tag-12">tag-12<\/button>/);
})().catch((error) => {
  console.error(error);
  process.exitCode = 1;
});
