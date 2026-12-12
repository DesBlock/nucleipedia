# frozen_string_literal: true

require "json"
require "open3"
require "yaml"

module SearchIndex
  class HistoryLookupError < StandardError; end

  REQUEST_TYPES = %w[
    http dns network tcp ssl headless file websocket code fuzz
  ].freeze
  TEMPLATE_REPO = "https://github.com/projectdiscovery/nuclei-templates"

  module_function

  def build(root, repository, history: nil)
    history ||= history_dates(repository)

    Dir[File.join(root, "**", "*.{yaml,yml}")].sort.filter_map do |path|
      template = parse(root, path)
      next unless template

      dates = history[template["path"]]
      unless dates
        begin
          dates = history_dates_for(repository, template["path"])
        rescue HistoryLookupError => e
          warn "Skipping template with unavailable Git history: #{template["path"]} (#{e.message})"
          next
        end
      end
      unless dates
        warn "Skipping template with no Git history: #{template["path"]}"
        next
      end

      template.merge(dates)
    end
  end

  def history_dates_for(repository, path)
    output, error, status = Open3.capture3(
      "git", "-C", repository, "log", "--follow", "--format=%cI",
      "--reverse", "--", path
    )
    unless status.success?
      raise HistoryLookupError, "git log failed: #{error.strip}"
    end

    dates = output.lines.map(&:strip).reject(&:empty?)
    return if dates.empty?

    { "added_at" => dates.first, "updated_at" => dates.last }
  end

  def history_dates(repository)
    shallow, error, status = Open3.capture3("git", "-C", repository, "rev-parse", "--is-shallow-repository")
    raise "Failed to inspect Git history in #{repository}: #{error}" unless status.success?
    if shallow.strip == "true"
      raise "Upstream repository is shallow; full Git history is required to calculate template dates"
    end

    output, error, status = Open3.capture3(
      "git", "-C", repository, "log", "--reverse", "--find-renames=50%",
      "--name-status", "--format=commit%x09%cI", "--", "*.yaml", "*.yml"
    )
    raise "Failed to read template Git history from #{repository}: #{error}" unless status.success?

    dates = {}
    commit_date = nil
    output.each_line do |line|
      if line.start_with?("commit\t")
        commit_date = line.chomp.split("\t", 2).last
        next
      end

      fields = line.chomp.split("\t")
      case fields.first
      when "A"
        dates[fields[1]] = { "added_at" => commit_date, "updated_at" => commit_date }
      when "M", "T"
        entry = dates[fields[1]] ||= { "added_at" => commit_date }
        entry["updated_at"] = commit_date
      when /\AR\d+\z/
        entry = dates.delete(fields[1]) || { "added_at" => commit_date }
        entry["updated_at"] = commit_date
        dates[fields[2]] = entry
      when "D"
        dates.delete(fields[1])
      end
    end

    dates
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

if $PROGRAM_NAME == __FILE__
  root = ARGV.fetch(0, "src_templates")
  output = ARGV.fetch(1, "search.json")
  repository = ARGV.fetch(2, "upstream")
  abort "Template directory not found: #{root}" unless File.directory?(root)
  abort "Template Git repository not found: #{repository}" unless File.directory?(File.join(repository, ".git"))

  templates = SearchIndex.build(root, repository)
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
end
