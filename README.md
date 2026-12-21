# Nucleipedia

Live Site: <https://desblock.github.io/nucleipedia/>

Interactive Nuclei Template Browser that displays, searches, and filters
[ProjectDiscovery's nuclei-templates](https://github.com/projectdiscovery/nuclei-templates),
built with [Jekyll](https://jekyllrb.com) and hosted on GitHub Pages.

The site is fully static. A Ruby build script parses nuclei templates and their
Git history (addition dates, first release tags) into a single JSON index, and
a small vanilla-JS app fetches that index in the browser to provide search,
filtering, and sorting.

## Features

- **Full-text search** across template ID, name, author, tags,
  severity, protocol type, and description (multi-term, debounced).
- **Faceted filters** for severity, tag, and protocol (http, dns, network,
  tcp, ssl, headless, file, websocket).
- **Date sorting** by original addition date (newest or oldest first),
  with newest-added templates shown first by default.
- **First-release tagging** — cards link the upstream nuclei-templates
  release that first shipped the template (rename-aware: moved templates keep
  their original release); templates added after the newest release show no
  link until that release is tagged.
- **Clickable tag chips** on every result to filter by that tag.
- **Deep-linkable filter state** — filters are encoded in the URL query
  string (`?q=xss&severity=critical&tag=cve`), so filtered views are shareable.
- **Source links** — a "View on GitHub" button on every expanded card
  links to its YAML file.
- **Expandable detail cards** — click a result to reveal the full
  description, impact, remediation, classification, metadata, all references,
  and the template's YAML settings and request blocks.
- **Always fresh** — a scheduled workflow re-syncs upstream templates daily.
- **Static & fast** — paginated rendering (100 items/page) keeps the DOM
  light even with ~15,000 templates.

## How it works

```mermaid
flowchart TD
    subgraph CI["GitHub Actions — on push, daily cron, or manual"]
        A[Checkout site repo] --> B["Cached upstream checkout<br/>clone or git pull<br/>projectdiscovery/nuclei-templates"]
        B --> D["scripts/build_search_index.rb<br/>parse YAML + Git history → normalize → JSON"]
        D --> E["search.json"]
        E --> F["Jekyll build<br/>(actions/jekyll-build-pages)"]
        F --> G["_site/search.json<br/>(single-page JSON index)"]
        G --> H["upload-pages-artifact<br/>→ deploy-pages"]
    end

    subgraph Browser["Visitor's browser (GitHub Pages)"]
        H --> I[index.html loads app.js]
        I --> J["fetch(BASE + '/search.json')"]
        J --> K["Build filter and sort controls<br/>(severity / tag / protocol)"]
        K --> L["Client-side search, filter & sort<br/>in-memory, debounced"]
        L --> M["Paginated result rendering<br/>+ URL query-string state"]
    end
```

In short:

1. **Sync** — the upstream checkout (git-ignored) is the single source of
   templates. The workflow caches it between runs and refreshes it with
   `git pull`, cloning only on a cache miss; `make sync` reuses it locally the
   same way. Date indexing requires the full Git history.
2. **Index** — `scripts/build_search_index.rb` reads every `*.yaml` file,
   extracts `id`, `info` fields, request-type blocks, and rename-aware original
   addition dates from upstream Git history, and writes `search.json`.
   Malformed YAML is skipped with a warning.
3. **Build and deploy** — Jekyll copies the index into `_site/`, which is
   published to GitHub Pages via Actions.
4. **Explore** — the browser fetches the index once and does all searching
   and filtering locally; no network requests per keystroke.

The index is generated explicitly before Jekyll runs, so it is included in
the Pages artifact even when the Pages Jekyll environment skips custom plugins.
The full-history upstream checkout is kept afterwards (it is Jekyll-excluded
and cached between CI runs), so re-syncs only pull the delta.

## Repository layout

```
.
├── .github/workflows/pages.yml      # sync → build → deploy pipeline
├── _config.yml                      # site configuration
├── scripts/
│   └── build_search_index.rb        # YAML → search.json generator
├── _layouts/default.html            # page shell (head, header, footer)
├── index.html                       # search UI (controls + results)
├── assets/
│   ├── css/style.css
│   └── js/app.js                     # client-side search & filter logic
├── Gemfile                           # local dev dependencies
├── Gemfile.lock                      # pinned gem versions
├── Makefile                          # local dev helpers
├── Dockerfile                        # container build + static serve
├── docker-compose.yml                # builds the image, publishes port 4000
├── .dockerignore                     # keeps the build context small
└── upstream/                         # nuclei-templates checkout (git-ignored)
```

## Running locally

### Prerequisites

| Tool | Version | Notes |
| ------ | --------- | ------- |
| Ruby | ≥ 2.7 (3.x recommended) | Use [rbenv](https://github.com/rbenv/rbenv) or [rvm](https://rvm.io) |
| Bundler | any recent | `gem install bundler` |
| Git | any recent | Used to clone/pull the upstream templates checkout |
| Node.js | any recent (LTS) | Only for the JS linter and front-end test (`npm install`) |

On Debian/Ubuntu you may need `ruby-full ruby-dev build-essential` before
`bundle install` will succeed.

### Setup

```bash
git clone https://github.com/DesBlock/nucleipedia.git
cd nucleipedia
bundle install
npm install   # only needed for `npm run lint` / the front-end test
```

Gems install into `vendor/bundle` inside the repo (configured via the
committed `.bundle/config`), so no root/sudo is needed.

### Run the dev server

Sync templates and serve in one step:

```bash
make serve
```

The first `make serve` clones the full nuclei-templates repository (a few
hundred MB, with Git history), so it can take a while. Afterwards re-syncs
only `git pull` the delta and stays fast.

Then open <http://localhost:4000>.

The Makefile also exposes the sync and serve steps individually:

```bash
make sync                    # clone (or pull) upstream, rebuild search.json
                             # from the upstream checkout
bundle install               # only needed once (or after Gemfile changes)
bundle exec jekyll serve     # serve without re-syncing templates
```

The index generator needs the full upstream Git history to calculate dates;
it fails explicitly if given a shallow clone.

Useful `jekyll serve` flags:

```bash
bundle exec jekyll serve --livereload          # auto-refresh on edits
bundle exec jekyll serve --drafts --port 4001 # if you add drafts
```

Because the index is generated straight from the `upstream/` checkout,
re-running `make sync` pulls new upstream templates; Jekyll rebuilds on the
next request in watch mode.

### Run with Docker

Build and serve the site in a container. Your host needs only Docker —
no Ruby or Node installation. Stop a running `make serve` first; both
serve on port 4000.

1. Build the image and start the site:

   ```bash
   docker compose up --build
   ```

   A Ruby build stage runs `make sync` and `jekyll build`; a Node stage
   serves the static output on port 4000. The first build clones the
   nuclei-templates repository; later builds reuse the cached clone.

2. Verify the site: open <http://localhost:4000>. The search and filter
   controls populate from the generated index.

New templates arrive only when you rebuild the image. By default a
rebuild reuses the cached clone and never pulls; set `REFRESH` to re-run
`make sync` and pull the delta:

```bash
REFRESH=$(date +%s) docker compose up --build
```

### Local development workflow

1. `make sync` to pull the latest templates and regenerate the search index.
2. Edit `scripts/build_search_index.rb`, `assets/js/app.js`, CSS, or
   `index.html` — Jekyll rebuilds automatically in serve mode.
3. Verify at <http://localhost:4000>, then commit and push; the Actions
   workflow builds and deploys on push to `main`.

## Testing checklist

Run through this after changing the index script or the front-end:

- [ ] **Unit tests**: `make test` (runs `ruby test/search_index_test.rb`
      and `node test/app_sort_test.js`).
- [ ] **Lint clean**: `make lint` (runs `npm run lint` and
      `bundle exec rubocop`) reports no offenses.
- [ ] **Index is generated**: run `make sync` and
      confirm `count` in `search.json` is in the thousands.
- [ ] **Build succeeds locally**: `bundle exec jekyll build` exits 0 and
      includes `search.json` in `_site/`.
- [ ] **Search works**: query `cve`, `xss`, a known template ID
      (e.g. `CVE-2021-44228`), and an author name; results update as you type.
- [ ] **Filters work**: severity (`critical`), a tag, and a protocol each
      narrow the result set; the stats line (`X / Y templates`) updates.
- [ ] **Date sorting**: switch between newest/oldest added; confirm the
      visible order changes.
- [ ] **Tag chips** on results set the tag filter when clicked.
- [ ] **Expandable cards**: clicking a template ID reveals its details
      (impact, YAML settings, request blocks); clicking again collapses.
- [ ] **Deep links**: copy the URL after filtering or sorting, paste into a fresh tab,
      and confirm the filters are restored.
- [ ] **Result links**: the "View on GitHub" button in an expanded card
      opens the correct file on GitHub.
- [ ] **Release links**: the release link on a card opens the upstream tag
      that first shipped the template; a template added after the newest tag
      shows no link.
- [ ] **Pagination**: "Show more" loads the next 100 items and hides itself
      at the end of the list.
- [ ] **baseurl**: if testing a project-page path, set
      `baseurl: "/REPO-NAME"` in `_config.yml` and confirm `search.json`
      and assets still resolve under the sub-path.
- [ ] **Malformed YAML resilience**: drop a garbage file into
      `upstream/http/`, run the index script — it should warn and skip
      the file, not fail. Remove the file afterwards.

## Configuration

| Key | Default | Purpose |
|-----|---------|---------|
| `url` / `baseurl` | `""` | Set for your Pages URL; `baseurl` is required for project pages |
| `templates_repo` | projectdiscovery/nuclei-templates | Upstream repo used for source links |

## Deployment

Deployment is automatic: push to `main` (or wait for the daily cron /
trigger it manually via **Actions → Build & deploy → Run workflow**).
Make sure **Settings → Pages → Source** is set to **GitHub Actions**.

## Troubleshooting

| Symptom | Fix |
| --------- | ----- |
| `search.json` 404s in production | Check that the **Sync templates & generate search index** workflow step succeeded and that Pages source is **GitHub Actions** |
| `bundle install` fails on native gems | Install build tools (`build-essential`, `ruby-dev`) or use a prebuilt Ruby (rbenv/rvm) |
| `bundle install` fails with a `PermissionError` writing to `/var/lib/gems/...` | Gems are installing into a system directory you can't write to. Run `bundle config set --local path 'vendor/bundle'` (or just use the committed `.bundle/config`, which does this for you) and re-run `bundle install` |
| Blank results page | Check the browser console for a `search.json` fetch error; with a non-empty `baseurl`, ensure you set it in `_config.yml` |
| Slow first load | The index is tens of MB uncompressed (gzipped it's much smaller). Consider trimming fields in the generator if needed |
| A template is missing from the index | Look for a `warn` line during build naming the skipped file (invalid YAML) |

## Credits & license

Template data belongs to [ProjectDiscovery](https://github.com/projectdiscovery)
and is governed by their upstream license. This site code is provided as-is
for exploration purposes.
