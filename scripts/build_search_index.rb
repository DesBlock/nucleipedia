# frozen_string_literal: true

require "json"
require "yaml"

module SearchIndex
  REQUEST_TYPES = %w[
    http dns network tcp ssl headless file websocket code fuzz
  ].freeze
  TEMPLATE_REPO = "https://github.com/projectdiscovery/nuclei-templates"

  module_function

  def build(root)
    Dir[File.join(root, "**", "*.{yaml,yml}")].sort.filter_map do |path|
      parse(root, path)
    end
  end

  def parse(root, path)
    data = YAML.safe_load(File.read(path), aliases: true)
    return unless data.is_a?(Hash) && data["id"]

    info = data["info"] || {}
    rel = path[(root.length + 1)..]

    {
      "id" => data["id"].to_s,
      "name" => info["name"].to_s,
      "author" => list(info["author"]).join(", "),
      "tags" => list(info["tags"]).uniq.sort,
      "severity" => list(info["severity"]).map(&:downcase),
      "types" => REQUEST_TYPES.select { |type| data.key?(type) },
      "refs" => list(info["reference"]).first(5),
      "desc" => info["description"].to_s.strip[0, 300],
      "path" => rel,
      "url" => "#{TEMPLATE_REPO}/blob/main/#{rel}"
    }
  rescue Psych::Exception, ArgumentError, Encoding::CompatibilityError
    warn "Skipping malformed template: #{path}"
    nil
  end

  def list(value)
    case value
    when nil then []
    when Array then value.map { |item| item.to_s.strip }.reject(&:empty?)
    else value.to_s.split(/[,\n]/).map(&:strip).reject(&:empty?)
    end
  end
end

root = ARGV.fetch(0, "src_templates")
output = ARGV.fetch(1, "search.json")
abort "Template directory not found: #{root}" unless File.directory?(root)

templates = SearchIndex.build(root)
abort "No valid templates found in #{root}" if templates.empty?

File.write(
  output,
  JSON.generate(
    "generated_at" => Time.now.utc.strftime("%Y-%m-%dT%H:%M:%SZ"),
    "count" => templates.length,
    "templates" => templates
  )
)
puts "Indexed #{templates.length} templates -> #{output}"
