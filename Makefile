TEMPLATES_REPO := https://github.com/projectdiscovery/nuclei-templates.git

.PHONY: sync serve lint test

# rev-parse (not -d) so a half-finished clone self-heals instead of hanging.
sync:
	if git -C upstream rev-parse --git-dir >/dev/null 2>&1; then \
		git -C upstream pull --ff-only; \
	else \
		rm -rf upstream; \
		git clone $(TEMPLATES_REPO) upstream; \
	fi
	ruby scripts/build_search_index.rb upstream search.json

serve: sync
	bundle install
	bundle exec jekyll serve

lint:
	npx eslint .
	bundle exec rubocop

test:
	node test/app_sort_test.js
	bundle exec ruby test/search_index_test.rb
