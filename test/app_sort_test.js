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

class Element {
  constructor(value = "") {
    this.value = value;
    this.listeners = {};
    this.innerHTML = "";
    this.hidden = false;
  }

  addEventListener(type, callback) {
    this.listeners[type] = callback;
  }

  appendChild() {}

  insertAdjacentHTML(_position, html) {
    this.innerHTML += html;
  }
}

async function loadApp(search = "") {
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
      json: () => Promise.resolve({ templates }),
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
  return [...results.innerHTML.matchAll(/title="[^"]+">([^<]+)<\/a>/g)]
    .map((match) => match[1]);
}

(async () => {
  const { elements, history } = await loadApp();
  assert.deepEqual(visibleIds(elements.results), ["new", "middle", "stable", "old"]);

  // Result cards show the release (addition) date only.
  assert.match(elements.results.innerHTML, /Released 2022-01-01</);
  assert.match(elements.results.innerHTML, /Released 2021-05-01</);
  assert.doesNotMatch(elements.results.innerHTML, /updated/);

  elements.sort.value = "added-asc";
  elements.sort.listeners.change();
  assert.deepEqual(visibleIds(elements.results), ["old", "stable", "middle", "new"]);
  assert.match(history.url, /sort=added-asc/);

  // Removed "updated" sort values fall back to the default sorting.
  const restored = await loadApp("?sort=updated-desc");
  assert.equal(restored.elements.sort.value, "added-desc");
  assert.deepEqual(visibleIds(restored.elements.results), ["new", "middle", "stable", "old"]);
})().catch((error) => {
  console.error(error);
  process.exitCode = 1;
});
