# frozen_string_literal: true

require 'json'
require 'open3'
require 'set'
require 'time'
require 'yaml'

module SearchIndex
  class HistoryLookupError < StandardError; end

  # Rename-aware Git history for every template path in the upstream
  # repository: the commit and date that first added it, the path in effect
  # at that commit, and the paths whose history was interrupted (deleted and
  # later re-created). `vacated` is bookkeeping for the history pass (paths
  # whose entry was removed and may be re-established); readers ignore it.
  History = Struct.new(:dates, :commits, :origins, :readded, :vacated, keyword_init: true)

  REQUEST_TYPES = %w[
    http dns network tcp ssl headless file websocket code javascript
  ].freeze
  TEMPLATE_REPO = 'https://github.com/projectdiscovery/nuclei-templates'

  # Top-level keys that already get a dedicated row in the expanded view
  # (id/info, self-contained, request blocks), so the "Template settings"
  # YAML must not repeat them.
  TOP_LEVEL_EXCLUDED = (%w[id info self-contained] + REQUEST_TYPES).freeze

  module_function

  # Runs one git command in `repository` and returns its stdout. quotePath is
  # off so git emits non-ASCII paths raw, matching the UTF-8 paths Dir[] gives.
  def git(repository, *args)
    output, error, status = Open3.capture3('git', '-C', repository, '-c', 'core.quotePath=false', *args)
    raise HistoryLookupError, "git #{args.join(' ')} failed in #{repository}: #{error.strip}" unless status.success?

    output
  end

  def build(repository, history: nil, tags: nil)
    history ||= GitHistory.template_history(repository)
    tags ||= Releases.release_order(repository)
    releases = Releases.first_release_map(repository, history, tags)

    Dir[File.join(repository, '**', '*.{yaml,yml}')].sort.filter_map do |path|
      template = parse(repository, path)
      next unless template

      begin
        added_at = history.dates[template['path']] ||
                   GitHistory.added_date_for(repository, template['path'])
      rescue HistoryLookupError => e
        warn "Skipping template with unavailable Git history: #{template['path']} (#{e.message})"
        next
      end
      unless added_at
        warn "Skipping template with no Git history: #{template['path']}"
        next
      end

      release = releases[template['path']]
      template.merge(
        'added_at' => added_at,
        'first_release' => release,
        'first_release_url' => Releases.tag_url(release)
      )
    end
  end

  def parse(repository, path)
    data = YAML.safe_load(File.read(path), aliases: true)
    return unless data.is_a?(Hash) && data['id']

    info = data['info'] || {}
    rel = path[(repository.length + 1)..]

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

  # Extracts rename-aware Git history from the upstream repository.
  module GitHistory
    module_function

    # Bulk history: one `git log` pass collects, per template path, the
    # commit and date that first added it. Renames carry the original entry
    # over, so moved templates keep their addition date, and `origins`
    # records the path in effect at that commit — needed to map a template
    # back to the release that first shipped it. `origins` holds only paths
    # whose origin differs from themselves; a missing entry means "the path
    # itself". Paths whose entry was vacated (deleted, or renamed away) and
    # later re-established are flagged in `readded`: their path alone would
    # resolve to the wrong era.
    def template_history(repository)
      shallow = SearchIndex.git(repository, 'rev-parse', '--is-shallow-repository')
      if shallow.strip == 'true'
        raise 'Upstream repository is shallow; full Git history is required to calculate template dates'
      end

      output = SearchIndex.git(
        repository, 'log', '--reverse', '--find-renames=50%',
        '--name-status', '--format=commit%x09%H%x09%cI', '--', '*.yaml', '*.yml'
      )

      history = History.new(dates: {}, commits: {}, origins: {},
                            readded: Set.new, vacated: Set.new)
      commit = nil
      commit_date = nil
      output.each_line do |line|
        if line.start_with?("commit\t")
          _label, commit, time = line.chomp.split("\t", 3)
          commit_date = utc_iso(time)
          next
        end

        fields = line.chomp.split("\t")
        apply_history_event(history, fields, commit, commit_date)
      end

      history
    end

    # One name-status event of the history log pass. `vacated` tracks paths
    # whose entry was removed (deleted, or renamed away); a path that becomes
    # occupied again was re-created rather than carried over, so its
    # pre-vacancy era must not count as its own — it is flagged in `readded`
    # so release resolution uses its (re-)adding commit instead of its path.
    def apply_history_event(history, fields, commit, commit_date)
      kind = fields.first
      old_path = fields[1]
      new_path = fields[2]

      case kind
      when 'A'
        history.dates[old_path] = commit_date
        history.commits[old_path] = commit
        # The add overwrites the carried entry, so an origin a rename left on
        # this path is stale; drop it and let the reader fall back to self.
        history.origins.delete(old_path)
        history.readded << old_path if history.vacated.delete?(old_path)
      when 'M', 'T'
        history.dates[old_path] ||= commit_date
        history.commits[old_path] ||= commit
      when /\AR\d+\z/
        history.vacated << old_path
        history.dates[new_path] = history.dates.delete(old_path) || commit_date
        history.commits[new_path] = history.commits.delete(old_path) || commit
        history.origins[new_path] = history.origins.delete(old_path) || old_path
        history.readded << new_path if history.vacated.delete?(new_path)
      when 'D'
        history.dates.delete(old_path)
        history.commits.delete(old_path)
        history.origins.delete(old_path)
        history.vacated << old_path
      end
    end

    def added_date_for(repository, path)
      output = SearchIndex.git(repository, 'log', '--follow', '--format=%cI',
                               '--reverse', '--', path)

      dates = output.lines.map(&:strip).reject(&:empty?)
      dates.empty? ? nil : utc_iso(dates.first)
    end

    # Git's %cI emits each commit's local time with its offset (+05:30, Z, ...),
    # which sorts incorrectly as strings; normalize every date to UTC.
    def utc_iso(time_string)
      Time.parse(time_string).utc.strftime('%Y-%m-%dT%H:%M:%SZ')
    end
  end

  # Maps template paths to the upstream release that first contained them.
  module Releases
    module_function

    # path => name of the first release tag that contained the template, or
    # nil when it landed after the newest tag. Rename-aware: templates resolve
    # through the path their adding commit used; when that original path never
    # appeared in a tagged tree (renamed within one release cycle, or before
    # the first release) the first tag carrying the current path is used;
    # re-added paths resolve through their re-addition commit.
    def first_release_map(repository, history, tags)
      return {} if tags.empty?

      path_tags = path_release_index(repository, tags)
      releases = {}
      # Re-added paths resolve through their re-addition commit; a path vacated
      # again after the re-addition has no current entry, so it is skipped.
      exact = history.readded.select { |path| history.commits.key?(path) }
      history.commits.each_key do |path|
        # Re-added paths are already in `exact` above and resolve via their
        # re-addition commit, not via a path lookup.
        next if history.readded.include?(path)

        origin = history.origins[path] || path
        release = path_tags[origin]
        if release.nil? && origin != path
          # The original path never appeared in a tagged tree (renamed within
          # one release cycle, or before the first release): the first tag
          # carrying the current path is its first release.
          release = path_tags[path]
        end
        if release
          releases[path] = release
        else
          # Neither path appears in any tagged tree; resolve via its commit.
          exact << path
        end
      end
      return releases if exact.empty?

      resolve_exact_releases(repository, tags, history, exact)
        .each { |path, release| releases[path] = release }
      releases
    end

    # Resolves the paths no tagged-tree lookup could place through their
    # adding commits. Walking the tags in release order and reading each
    # tag's newly reachable commits (`git rev-list prev..tag`) assigns every
    # commit to the first tag whose delta contains it — the first delta a
    # commit appears in is exactly its first release, nested tags or not.
    # One batched git call per tag instead of one per path; commits no tag
    # ever reaches (added after the newest tag) stay nil.
    def resolve_exact_releases(repository, tags, history, exact)
      paths_by_commit = Hash.new { |index, sha| index[sha] = [] }
      exact.each { |path| paths_by_commit[history.commits[path]] << path }

      results = exact.to_h { |path| [path, nil] }
      resolved = Set.new
      previous = nil
      tags.each do |tag|
        shas = if previous
                 SearchIndex.git(repository, 'rev-list', "#{previous}..#{tag}")
               else
                 SearchIndex.git(repository, 'rev-list', tag)
               end
        previous = tag
        shas.each_line do |line|
          sha = line.chomp
          next unless paths_by_commit.key?(sha) && resolved.add?(sha)

          paths_by_commit[sha].each { |path| results[path] = tag }
        end
      end
      results
    end

    # GitHub releases URL for a tag, or nil when there is no tag.
    def tag_url(tag)
      tag && "#{TEMPLATE_REPO}/releases/tag/#{tag}"
    end

    # Release tags that shipped at least one template, newest first: the
    # option list for the client-side release filter. Takes the tag list
    # from release_order (oldest-first, hence the reverse) instead of
    # re-reading it; tags whose tree never introduced a template are left
    # out.
    def shipped(tags, templates)
      shipped = templates.filter_map { |template| template['first_release'] }.to_set
      tags.select { |tag| shipped.include?(tag) }.reverse
    end

    # Top-level release keys for search.json: the newest release that
    # shipped at least one template, that release's URL, and every shipped
    # release newest first (the release filter's option list). Deriving
    # "latest" from the shipped list — not the raw tag list — keeps the
    # summary row and the dropdown naming the same release even when the
    # newest tag ships nothing (upstream carries such tags).
    def summary_keys(tags, templates)
      releases = shipped(tags, templates)
      latest = releases.first
      {
        'latest_release' => latest,
        'latest_release_url' => tag_url(latest),
        'releases' => releases
      }
    end

    # Release tags in order. Git's own v:refname sort misplaces tags without
    # the leading "v" (upstream carries a stray "10.2.4"), so compare numeric
    # version segments here and break ties by tag name.
    def release_order(repository)
      output = SearchIndex.git(repository, 'tag')

      output.lines.map(&:chomp).reject(&:empty?).sort_by { |tag| version_key(tag) }
    end

    # A segment carrying a pre-release suffix ("4-rc1") ranks below the same
    # segment without one, so 10.2.4-rc1 sorts before 10.2.4 as semver says.
    def version_key(name)
      segments = name.sub(/\Av/, '').split('.').map do |segment|
        match = segment.match(/\A(\d+)(.*)\z/)
        if match
          match[2].empty? ? [0, match[1].to_i, ''] : [-1, match[1].to_i, match[2]]
        else
          [1, 0, segment]
        end
      end
      [segments, name]
    end

    # path => the first tag (in release order) whose tree contains that path.
    def path_release_index(repository, tags)
      index = {}
      tags.each do |tag|
        SearchIndex.git(repository, 'ls-tree', '-r', '--name-only', tag)
                   .each_line { |path| index[path.chomp] ||= tag }
      end
      index
    end
  end
end

if $PROGRAM_NAME == __FILE__
  root = ARGV.fetch(0, 'upstream')
  output = ARGV.fetch(1, 'search.json')
  abort "Template directory not found: #{root}" unless File.directory?(root)
  abort "Template Git repository not found: #{root}" unless File.directory?(File.join(root, '.git'))

  # One tag listing feeds the build and the top-level release keys below.
  tags = SearchIndex::Releases.release_order(root)
  templates = SearchIndex.build(root, tags: tags)
  abort "No valid templates found in #{root}" if templates.empty?

  File.write(
    output,
    JSON.generate(
      'generated_at' => Time.now.utc.strftime('%Y-%m-%dT%H:%M:%SZ'),
      'count' => templates.length,
      **SearchIndex::Releases.summary_keys(tags, templates),
      'templates' => templates
    )
  )
  puts "Indexed #{templates.length} templates -> #{output}"
end
