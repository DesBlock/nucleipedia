# Nucleipedia

Interactive Nuclei Template Browser that displays, searches, and filters
[ProjectDiscovery's nuclei-templates](https://github.com/projectdiscovery/nuclei-templates),
built with [Jekyll](https://jekyllrb.com) and hosted on GitHub Pages.

The site is fully static — there is no backend. A Jekyll plugin parses every
nuclei template at build time into a single JSON index, and a small vanilla-JS
app fetches that index in the browser to provide instant search and filtering.

## Features

- 🔍 **Instant full-text search** across template ID, name, author, tags,
  severity, protocol type, and description (multi-term, debounced).
- 🎛️ **Faceted filters** for severity, tag, and protocol (http, dns, network,
  tcp, ssl, headless, file, websocket).
- 🏷️ **Clickable tag chips** on every result to filter by that tag.
- 🔗 **Deep-linkable filter state** — filters are encoded in the URL query
  string (`?q=xss&severity=critical&tag=cve`), so filtered views are shareable.
- 📄 **Source links** — every result links to its YAML file on GitHub.
- ♻️ **Always fresh** — a scheduled workflow re-syncs upstream templates daily.
- ⚡ **Static & fast** — paginated rendering (100 items/page) keeps the DOM
  light even with ~9,000 templates.

## How it works

```mermaid
flowchart TD
    subgraph CI["GitHub Actions — on push, daily cron, or manual"]
        A[Checkout site repo] --> B["git clone --depth 1<br/>projectdiscovery/nuclei-templates"]
        B --> C["src_templates/<br/>(template category YAML files)"]
        C --> D["Jekyll build<br/>(actions/jekyll-build-pages)"]
        D --> E["_plugins/templates_generator.rb<br/>parse YAML → normalize → JSON"]
        E --> F["_site/search.json<br/>(single-page JSON index)"]
        F --> G["upload-pages-artifact<br/>→ deploy-pages"]
    end

    subgraph Browser["Visitor's browser (GitHub Pages)"]
        G --> H[index.html loads app.js]
        H --> I["fetch(BASE + '/search.json')"]
        I --> J["Build filter dropdowns<br/>(severity / tag / protocol)"]
        J --> K["Client-side search & filter<br/>in-memory, debounced"]
        K --> L["Paginated result rendering<br/>+ URL query-string state"]
    end
```

In short:

1. **Sync** — CI shallow-clones the upstream nuclei-templates repo and copies
   its template directories into `src_templates/` (git-ignored).
2. **Index** — the `TemplatesGenerator` plugin reads every `*.yaml` file,
   extracts `id`, `info` fields, and the request-type blocks, and emits a
   compact `/search.json` page. Malformed YAML is skipped with a warning
   rather than failing the build.
3. **Deploy** — the built `_site/` is published to GitHub Pages via Actions.
4. **Explore** — the browser fetches the index once and does all searching
   and filtering locally; no network requests per keystroke.

> **Why GitHub Actions instead of the built-in Pages builder?**
> GitHub Pages' default builder runs the whitelisted `github-pages` gem and
> ignores custom plugins in `_plugins/`. Building with Actions (via
> `actions/jekyll-build-pages`) supports custom plugins, which this site
> relies on.

## Repository layout

```
.
├── .github/workflows/pages.yml      # sync → build → deploy pipeline
├── _config.yml                      # site + plugin configuration
├── _plugins/
│   └── templates_generator.rb        # YAML → /search.json generator
├── _layouts/default.html             # page shell (head, header, footer)
├── index.html                        # search UI (controls + results)
├── assets/
│   ├── css/style.css
│   └── js/app.js                     # client-side search & filter logic
├── Gemfile                           # local dev dependencies
├── Makefile                           # local dev helpers
└── src_templates/                      # synced YAML (git-ignored)
```

## Running locally

### Prerequisites

| Tool | Version | Notes |
|------|---------|-------|
| Ruby | ≥ 2.7 (3.x recommended) | Use [rbenv](https://github.com/rbenv/rbenv) or [rvm](https://rvm.io) |
| Bundler | any recent | `gem install bundler` |
| Git | any recent | Used to clone upstream templates |

On Debian/Ubuntu you may need `ruby-full ruby-dev build-essential` before
`bundle install` will succeed.

### Setup

```bash
git clone https://github.com/DesBlock/nuclei-template-explorer.git
cd nuclei-template-explorer
bundle install
```

### Run the dev server

The easiest way — sync templates and serve in one step:

```bash
make serve
```

Then open <http://localhost:4000>.

The Makefile also exposes the steps individually if you prefer:

```bash
make sync          # clone nuclei-templates into src_templates/ (refresh as needed)
bundle exec jekyll serve
```

Useful `jekyll serve` flags:

```bash
bundle exec jekyll serve --livereload          # auto-refresh on edits
bundle exec jekyll serve --drafts --port 4001 # if you add drafts
```

Because `src_templates/` is just data, re-running `make sync` picks up new
upstream templates; Jekyll rebuilds on the next request in watch mode.

### Local development workflow

1. `make sync` to pull the latest templates.
2. Edit `_plugins/templates_generator.rb`, `assets/js/app.js`, CSS, or
   `index.html` — Jekyll rebuilds automatically in serve mode.
3. Verify at <http://localhost:4000>, then commit and push; the Actions
   workflow builds and deploys on push to `main`.

## Testing checklist

Run through this after changing the generator plugin or the front-end:

- [ ] **Build succeeds locally**: `bundle exec jekyll build` exits 0.
- [ ] **Index is generated**: check for the log line
      `templates: indexed NNNNN templates -> /search.json`, and confirm
      `count` in `_site/search.json` is in the thousands.
- [ ] **Search works**: query `cve`, `xss`, a known template ID
      (e.g. `CVE-2021-44228`), and an author name; results update as you type.
- [ ] **Filters work**: severity (`critical`), a tag, and a protocol each
      narrow the result set; the stats line (`X / Y templates`) updates.
- [ ] **Tag chips** on results set the tag filter when clicked.
- [ ] **Deep links**: copy the URL after filtering, paste into a fresh tab,
      and confirm the filters are restored.
- [ ] **Result links**: a template ID opens the correct file on GitHub.
- [ ] **Pagination**: "Show more" loads the next 100 items and hides itself
      at the end of the list.
- [ ] **baseurl**: if testing a project-page path, set
      `baseurl: "/REPO-NAME"` in `_config.yml` and confirm `search.json`
      and assets still resolve under the sub-path.
- [ ] **Malformed YAML resilience**: drop a garbage file into
      `src_templates/http/`, rebuild — the build should warn and skip it,
      not fail. Remove the file afterwards.

## Configuration

| Key | Default | Purpose |
|-----|---------|---------|
| `url` / `baseurl` | `""` | Set for your Pages URL; `baseurl` is required for project pages |
| `templates_dir` | `src_templates` | Where synced YAML templates live (read by the plugin only) |
| `templates_repo` | projectdiscovery/nuclei-templates | Upstream repo used for source links |

## Deployment

Deployment is automatic: push to `main` (or wait for the daily cron /
trigger it manually via **Actions → Build & deploy → Run workflow**).
Make sure **Settings → Pages → Source** is set to **GitHub Actions**.

## Troubleshooting

| Symptom | Fix |
|---------|-----|
| `search.json` 404s in production | Pages source must be **GitHub Actions**, not "Deploy from a branch" — the branch builder ignores `_plugins/` |
| `bundle install` fails on native gems | Install build tools (`build-essential`, `ruby-dev`) or use a prebuilt Ruby (rbenv/rvm) |
| Blank results page | Check the browser console for a `search.json` fetch error; with a non-empty `baseurl`, ensure you set it in `_config.yml` |
| Slow first load | Expected — the index is a few MB uncompressed (gzipped it's much smaller). Consider trimming fields in the generator if needed |
| A template is missing from the index | Look for a `warn` line during build naming the skipped file (invalid YAML) |

## Credits & license

Template data belongs to [ProjectDiscovery](https://github.com/projectdiscovery)
and is governed by their upstream license. This site code is provided as-is
for exploration purposes.
