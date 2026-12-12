TEMPLATES_REPO := https://github.com/projectdiscovery/nuclei-templates.git

sync:
	rm -rf src_templates upstream
	git clone --depth 1 $(TEMPLATES_REPO) upstream
	mkdir -p src_templates
	find upstream -mindepth 1 -maxdepth 1 -type d ! -name '.*' -exec cp -r {} src_templates/ \;
	rm -rf upstream

serve: sync
	ruby scripts/build_search_index.rb
	bundle install
	bundle exec jekyll serve
