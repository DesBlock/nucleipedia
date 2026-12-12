# frozen_string_literal: true

module Jekyll
  # Virtual page that serves raw JSON instead of Liquid-rendered content.
  class SearchJsonPage < Page
    attr_writer :content

    def initialize(site, dir, name, content)
      @site     = site
      @base     = site.source
      @dir      = dir
      @name     = name
      @ext      = File.extname(name)
      @basename = File.basename(name, @ext)
      @data     = {}
      self.content = content
    end

    def output_ext
      @ext
    end
  end

  # Parses every nuclei template YAML in site.templates_dir into /search.json,
  # which assets/js/app.js fetches for client-side search & filtering.
  class TemplatesGenerator < Generator
    priority :very_high
    safe true

    # Top-level YAML keys that indicate a template's request type.
    REQUEST_TYPES = %w[
      http dns network tcp ssl headless file websocket code fuzz
    ].freeze

    def generate(site)
      root = File.join(site.source, site.config["templates_dir"] || "src_templates")
      return unless File.directory?(root)

      items = Dir[File.join(root, "**", "*.{yaml,yml}")].sort.map { |path|
        parse(root, path)
      }.compact

      payload = JSON.generate(
        "generated_at" => Time.now.utc.strftime("%Y-%m-%dT%H:%M:%SZ"),
        "count"        => items.length,
        "templates"    => items
      )
      site.pages << SearchJsonPage.new(site, "", "search.json", payload)
      Jekyll.logger.info "templates:", "indexed #{items.length} templates -> /search.json"
    end

    private

    def parse(root, path)
      data = YAML.safe_load(File.read(path), aliases: true)
      return unless data.is_a?(Hash) && data["id"]

      info  = data["info"] || {}
      types = REQUEST_TYPES.select { |k| data.key?(k) }
      rel   = path[(root.length + 1)..]

      {
        "id"       => data["id"].to_s,
        "name"     => info["name"].to_s,
        "author"   => list(info["author"]).join(", "),
        "tags"     => list(info["tags"]).uniq.sort,
        "severity" => list(info["severity"]).map { |s| s.downcase },
        "types"    => types,
        "refs"     => list(info["reference"]).first(5),
        "desc"     => info["description"].to_s.strip[0, 300],
        "path"     => rel,
        "url"      => "#{root_url(rel)}"
      }
    rescue Psych::Exception, ArgumentError, Encoding::CompatibilityError
      nil # skip malformed YAML rather than failing the build
    end

    def root_url(rel)
      "#{site_repo}/blob/main/#{rel}"
    end

    def site_repo
      @site_repo ||= "https://github.com/projectdiscovery/nuclei-templates"
    end

    # nuclei uses both scalars and lists (and comma strings) for these fields
    def list(value)
      case value
      when nil   then []
      when Array then value.map { |v| v.to_s.strip }.reject(&:empty?)
      else value.to_s.split(/[,\n]/).map(&:strip).reject(&:empty?)
      end
    end
  end
end
