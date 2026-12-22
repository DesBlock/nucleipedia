# ---- Build stage: sync templates + build the Jekyll site ----
FROM ruby:3.3-slim AS build

# git: used by make sync and scripts/build_search_index.rb.
# make: runs the Makefile targets. build-essential: native gems
# (eventmachine, http_parser.rb, bigdecimal) compile from source against it.
RUN apt-get update -qq \
 && apt-get install -y --no-install-recommends git make build-essential \
 && rm -rf /var/lib/apt/lists/*

WORKDIR /srv/nucleipedia

# Gems first, so this layer stays cached until Gemfile/Gemfile.lock change.
# rubocop/minitest only run on the host, so skip the test and development
# groups in the image.
COPY Gemfile Gemfile.lock ./
ENV BUNDLE_WITHOUT="test development"
RUN bundle install

# Sync before the site sources: the index rebuild (~47s) then re-runs only
# when Makefile or scripts/ change, not on every site edit. The cache mount
# keeps the ~1 GB clone between builds, but the clone is invisible to
# BuildKit's cache key — a plain rebuild never re-runs this step. REFRESH
# busts the layer (docker-compose.yml forwards it) to pull new templates and
# rebuild the index; `docker builder prune` resets a clone that diverged
# from upstream (e.g. a force-push that breaks `git pull --ff-only`).
ARG REFRESH=0
COPY Makefile ./
COPY scripts ./scripts/
RUN --mount=type=cache,target=/srv/nucleipedia/upstream REFRESH=$REFRESH make sync

# Site sources; .dockerignore keeps .git, node_modules, upstream, vendor,
# _site, search.json and other build artifacts out of the context.
COPY . .

# --baseurl '' serves the site from the container root instead of the
# GitHub Pages /nucleipedia subpath: relative_url links and window.BASE
# (the fetch of search.json) must resolve without the prefix.
RUN bundle exec jekyll build --baseurl ''

# Same check CI runs (pages.yml): fail the build on an empty or
# release-inconsistent index.
RUN ruby -rjson -e 'index = JSON.parse(File.read("_site/search.json")); count = index["count"].to_i; templates = index["templates"].to_a; releases = index["releases"].to_a; firsts = templates.filter_map { |t| t["first_release"] }; abort "Search index is empty or incomplete" unless count.positive? && templates.length == count; abort "Release keys disagree with the templates" unless (firsts.empty? && releases.empty? && index["latest_release"].nil?) || (!firsts.empty? && releases.sort == firsts.uniq.sort && index["latest_release"] == releases.first)'

# ---- Serve stage: node static server ----
FROM node:22-alpine AS serve
WORKDIR /srv/nucleipedia

# Install before copying the site so this layer survives site edits.
RUN npm install -g serve@14
COPY --from=build /srv/nucleipedia/_site ./
USER node
EXPOSE 4000
CMD ["serve", "-l", "4000", "."]