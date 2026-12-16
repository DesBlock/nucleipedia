TEMPLATES_REPO := https://github.com/projectdiscovery/nuclei-templates.git

sync:
	rm -rf src_templates upstream
	git clone $(TEMPLATES_REPO) upstream
	mkdir -p src_templates
	find upstream -mindepth 1 -maxdepth 1 -type d ! -name '.*' -exec cp -r {} src_templates/ \;
	ruby scripts/build_search_index.rb src_templates search.json upstream
	rm -rf upstream

serve: sync
	bundle install
	bundle exec jekyll serve

lint:
	npx eslint .
	bundle exec rubocop

test:
	node test/app_sort_test.js
	bundle exec ruby test/search_index_test.rb
