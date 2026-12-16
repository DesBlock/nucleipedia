# frozen_string_literal: true

require 'json'
require 'open3'
require 'time'
require 'yaml'

module SearchIndex
  class HistoryLookupError < StandardError; end

  REQUEST_TYPES = %w[
    http dns network tcp ssl headless file websocket code javascript
  ].freeze
  TEMPLATE_REPO = 'https://github.com/projectdiscovery/nuclei-templates'

  # Top-level keys that already get a dedicated row in the expanded view
  # (id/info, self-contained, request blocks), so the "Template settings"
  # YAML must not repeat them.
  TOP_LEVEL_EXCLUDED = (%w[id info self-contained] + REQUEST_TYPES).freeze

  module_function

  def build(root, repository, history: nil)
    history ||= added_dates(repository)

    Dir[File.join(root, '**', '*.{yaml,yml}')].sort.filter_map do |path|
      template = parse(root, path)
      next unless template

      begin
        added_at = history[template['path']] || added_date_for(repository, template['path'])
      rescue HistoryLookupError => e
        warn "Skipping template with unavailable Git history: #{template['path']} (#{e.message})"
        next
      end
      unless added_at
        warn "Skipping template with no Git history: #{template['path']}"
        next
      end

      template.merge('added_at' => added_at)
    end
  end

  def added_date_for(repository, path)
    output, error, status = Open3.capture3(
      'git', '-C', repository, 'log', '--follow', '--format=%cI',
      '--reverse', '--', path
    )
    raise HistoryLookupError, "git log failed: #{error.strip}" unless status.success?

    dates = output.lines.map(&:strip).reject(&:empty?)
    dates.empty? ? nil : utc_iso(dates.first)
  end

  # Git's %cI emits each commit's local time with its offset (+05:30, Z, ...),
  # which sorts incorrectly as strings; normalize every date to UTC.
  def utc_iso(time_string)
    Time.parse(time_string).utc.strftime('%Y-%m-%dT%H:%M:%SZ')
  end

  # Bulk path => addition-date map for the whole upstream repository.
  def added_dates(repository)
    shallow, error, status = Open3.capture3('git', '-C', repository, 'rev-parse', '--is-shallow-repository')
    raise "Failed to inspect Git history in #{repository}: #{error}" unless status.success?
    if shallow.strip == 'true'
      raise 'Upstream repository is shallow; full Git history is required to calculate template dates'
    end

    output, error, status = Open3.capture3(
      'git', '-C', repository, 'log', '--reverse', '--find-renames=50%',
      '--name-status', '--format=commit%x09%cI', '--', '*.yaml', '*.yml'
    )
    raise "Failed to read template Git history from #{repository}: #{error}" unless status.success?

    dates = {}
    commit_date = nil
    output.each_line do |line|
      if line.start_with?("commit\t")
        commit_date = utc_iso(line.chomp.split("\t", 2).last)
        next
      end

      fields = line.chomp.split("\t")
      case fields.first
      when 'A'
        dates[fields[1]] = commit_date
      when 'M', 'T'
        dates[fields[1]] ||= commit_date
      when /\AR\d+\z/
        dates[fields[2]] = dates.delete(fields[1]) || commit_date
      when 'D'
        dates.delete(fields[1])
      end
    end

    dates
  end

  def parse(root, path)
    data = YAML.safe_load(File.read(path), aliases: true)
    return unless data.is_a?(Hash) && data['id']

    info = data['info'] || {}
    rel = path[(root.length + 1)..]

    {
      'id' => data['id'].to_s,
      'name' => info['name'].to_s,
      'author' => list(info['author']).join(', '),
      'tags' => list(info['tags']).uniq.sort,
      'severity' => list(info['severity']).map(&:downcase),
      'types' => REQUEST_TYPES.select { |type| data.key?(type) },
      'refs' => list(info['reference']),
      'desc' => info['description'].to_s.strip,
      'impact' => info['impact'].to_s.strip,
      'remediation' => info['remediation'].to_s.strip,
      'classification' => mapping(info['classification']),
      'metadata' => mapping(info['metadata']),
      'self-contained' => boolean(data['self-contained']),
      'top-level' => top_level_yaml(data),
      'request-blocks' => request_blocks_yaml(data),
      'path' => rel,
      'url' => "#{TEMPLATE_REPO}/blob/main/#{rel}"
    }
  rescue Psych::Exception, ArgumentError, Encoding::CompatibilityError
    warn "Skipping malformed template: #{path}"
    nil
  end

  # Non-info top-level fields that describe template behavior (flags,
  # filters, variables, workflow sub-templates, flow engine), serialized
  # as a YAML string for display in the expanded view.
  def top_level_yaml(data)
    yaml_section(data.reject { |key, _| TOP_LEVEL_EXCLUDED.include?(key) })
  end

  # Protocol request blocks (http, dns, tcp, code, ...) as a YAML string.
  def request_blocks_yaml(data)
    yaml_section(data.slice(*REQUEST_TYPES))
  end

  def yaml_section(hash)
    return '' if hash.empty?

    YAML.dump(hash).sub(/\A---\n/, '').chomp
  end

  # Stringify YAML mappings (e.g. classification, metadata) into a flat,
  # key-sorted hash so JSON output stays stable.
  def mapping(value)
    return {} unless value.is_a?(Hash)

    value.each_with_object({}) do |(key, val), result|
      result[key.to_s.strip] = val.is_a?(Array) ? val.map(&:to_s) : val.to_s.strip
    end.sort.to_h
  end

  def list(value)
    case value
    when nil then []
    when Array then value.map { |item| item.to_s.strip }.reject(&:empty?)
    else value.to_s.split(/[,\n]/).map(&:strip).reject(&:empty?)
    end
  end

  # Normalizes the optional `self-contained` flag to true/false, keeping nil
  # when the template doesn't set it.
  def boolean(value)
    return nil if value.nil?

    [true, 'true'].include?(value)
  end
end

if $PROGRAM_NAME == __FILE__
  root = ARGV.fetch(0, 'src_templates')
  output = ARGV.fetch(1, 'search.json')
  repository = ARGV.fetch(2, 'upstream')
  abort "Template directory not found: #{root}" unless File.directory?(root)
  abort "Template Git repository not found: #{repository}" unless File.directory?(File.join(repository, '.git'))

  templates = SearchIndex.build(root, repository)
  abort "No valid templates found in #{root}" if templates.empty?

  File.write(
    output,
    JSON.generate(
      'generated_at' => Time.now.utc.strftime('%Y-%m-%dT%H:%M:%SZ'),
      'count' => templates.length,
      'templates' => templates
    )
  )
  puts "Indexed #{templates.length} templates -> #{output}"
end
