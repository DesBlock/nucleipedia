const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const vm = require("node:vm");

const source = fs.readFileSync(path.join(__dirname, "../assets/js/app.js"), "utf8");
const templates = [
  template("old", "2020-01-01T00:00:00Z", "2024-01-01T00:00:00Z"),
  template("middle", "2022-01-01T00:00:00Z", "2025-01-01T00:00:00Z"),
  template("new", "2024-01-01T00:00:00Z", "2023-01-01T00:00:00Z"),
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

function template(id, addedAt, updatedAt) {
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
    updated_at: updatedAt,
  };
}

function visibleIds(results) {
  return [...results.innerHTML.matchAll(/title="[^"]+">([^<]+)<\/a>/g)]
    .map((match) => match[1]);
}

(async () => {
  const { elements, history } = await loadApp();
  assert.deepEqual(visibleIds(elements.results), ["new", "middle", "old"]);

  elements.sort.value = "added-asc";
  elements.sort.listeners.change();
  assert.deepEqual(visibleIds(elements.results), ["old", "middle", "new"]);
  assert.match(history.url, /sort=added-asc/);

  elements.sort.value = "updated-desc";
  elements.sort.listeners.change();
  assert.deepEqual(visibleIds(elements.results), ["middle", "old", "new"]);

  const restored = await loadApp("?sort=updated-asc");
  assert.equal(restored.elements.sort.value, "updated-asc");
  assert.deepEqual(visibleIds(restored.elements.results), ["new", "old", "middle"]);
})().catch((error) => {
  console.error(error);
  process.exitCode = 1;
});
