# frozen_string_literal: true

require 'fileutils'
require 'minitest/autorun'
require 'open3'
require 'tmpdir'

require_relative '../scripts/build_search_index'

class SearchIndexTest < Minitest::Test
  def setup
    @workspace = Dir.mktmpdir('nucleipedia-test-', File.expand_path('..', __dir__))
    @repository = File.join(@workspace, 'upstream')
    @templates = File.join(@workspace, 'src_templates')
    FileUtils.mkdir_p(@repository)
    run_git(@repository, 'init', '--quiet')
    run_git(@repository, 'config', 'user.name', 'Test')
    run_git(@repository, 'config', 'user.email', 'test@example.com')
  end

  def teardown
    FileUtils.remove_entry(@workspace)
  end

  def test_build_tracks_original_addition_across_rename_without_updated_date
    original_path = File.join(@repository, 'legacy', 'template.yaml')
    FileUtils.mkdir_p(File.dirname(original_path))
    File.write(original_path, template_yaml)
    commit('2024-01-10T12:00:00Z', 'add template')

    current_path = File.join(@repository, 'http', 'template.yaml')
    FileUtils.mkdir_p(File.dirname(current_path))
    run_git(@repository, 'mv', 'legacy/template.yaml', 'http/template.yaml')
    commit('2024-02-10T12:00:00Z', 'move template')

    File.write(current_path, template_yaml.sub('Template', 'Updated template'))
    commit('2024-03-10T12:00:00Z', 'update template')

    indexed_path = File.join(@templates, 'http', 'template.yaml')
    FileUtils.mkdir_p(File.dirname(indexed_path))
    FileUtils.cp(current_path, indexed_path)

    template = SearchIndex.build(@templates, @repository).first

    assert_equal '2024-01-10T12:00:00Z', template['added_at']
    refute template.key?('updated_at')
  end

  def test_build_normalizes_commit_dates_to_utc
    template_path = File.join(@repository, 'http', 'offset.yaml')
    FileUtils.mkdir_p(File.dirname(template_path))
    File.write(template_path, template_yaml)
    # 17:30 at +05:30 is 12:00 UTC; %cI keeps the committer's local offset,
    # so the index must normalize it or string sorting interleaves offsets.
    commit('2024-01-10T17:30:00+05:30', 'add template')

    indexed_path = File.join(@templates, 'http', 'offset.yaml')
    FileUtils.mkdir_p(File.dirname(indexed_path))
    FileUtils.cp(template_path, indexed_path)

    template = SearchIndex.build(@templates, @repository).first

    assert_equal '2024-01-10T12:00:00Z', template['added_at']
  end

  def test_missing_bulk_history_falls_back_and_skips_only_templates_without_history
    tracked_path = File.join(@repository, 'http', 'tracked.yaml')
    FileUtils.mkdir_p(File.dirname(tracked_path))
    File.write(tracked_path, template_yaml)
    commit('2024-04-10T12:00:00Z', 'add tracked template')

    tracked_index_path = File.join(@templates, 'http', 'tracked.yaml')
    missing_index_path = File.join(@templates, 'http', 'missing.yaml')
    FileUtils.mkdir_p(File.dirname(tracked_index_path))
    FileUtils.cp(tracked_path, tracked_index_path)
    File.write(missing_index_path, template_yaml.sub('test-template', 'missing-template'))

    templates = nil
    _stdout, stderr = capture_io do
      templates = SearchIndex.build(@templates, @repository, history: {})
    end

    assert_equal(['http/tracked.yaml'], templates.map { |template| template['path'] })
    assert_equal '2024-04-10T12:00:00Z', templates.first['added_at']
    refute templates.first.key?('updated_at')
    assert_includes stderr, 'Skipping template with no Git history: http/missing.yaml'
  end

  def test_parse_indexes_non_info_top_level_fields
    index_path = write_template('http/vars.yaml', <<~YAML)
      id: vars-template
      info:
        name: Variables template
      self-contained: true
      variables:
        usernames:
          - admin
          - root
      http:
        - path:
            - "/{{usernames}}/"
          matchers:
            - type: word
              words:
                - "welcome admin"
    YAML

    template = SearchIndex.parse(@templates, index_path)

    assert_equal true, template['self-contained']
    assert_includes template['top-level'], 'usernames'
    assert_includes template['top-level'], '- admin'
    # No YAML document header or trailing blank line in the serialized sections.
    refute_match(/\A---/, template['top-level'])
    refute template['top-level'].end_with?("\n\n")
    assert_match(/path:/, template['request-blocks'])
    assert_includes template['request-blocks'], 'welcome admin'
  end

  def test_parse_indexes_javascript_request_blocks
    index_path = write_template('javascript/engine.yaml', <<~YAML)
      id: js-template
      info:
        name: JavaScript template
      javascript:
        - engine: duktape
          inline: |
            function main() { }
    YAML

    template = SearchIndex.parse(@templates, index_path)

    assert_equal ['javascript'], template['types']
    assert_match(/engine: duktape/, template['request-blocks'])
    # javascript is a request type, so it never lands in the settings YAML.
    refute_includes template['top-level'], 'javascript'
  end

  def test_parse_indexes_request_blocks_for_protocol_templates
    index_path = write_template('dns/query.yaml', <<~YAML)
      id: dns-template
      info:
        name: DNS template
      dns:
        - name: "{{FQDN}}"
          type: NS
          matchers:
            - type: word
              words:
                - "ns1"
    YAML

    template = SearchIndex.parse(@templates, index_path)

    assert_equal ['dns'], template['types']
    assert_match(/type: NS/, template['request-blocks'])
    assert_includes template['request-blocks'], 'ns1'
    # Request blocks get their own row, so they stay out of the settings YAML.
    assert_empty template['top-level']
  end

  def test_parse_indexes_full_info_fields
    index_path = write_template('http/full.yaml', full_template_yaml)

    template = SearchIndex.parse(@templates, index_path)

    assert_equal 'Full impact description.', template['impact']
    assert_equal 'Apply the fix.', template['remediation']
    assert_equal({ 'cve-id' => 'CVE-2024-0001', 'cvss-score' => '7.5' },
                 template['classification'])
    assert_equal({ 'verified' => 'true', 'vendor' => 'acme' }, template['metadata'])
    assert_equal ['https://example.com/1', 'https://example.com/2'], template['refs']
  end

  private

  def template_yaml
    <<~YAML
      id: test-template
      info:
        name: Template
      http:
        - method: GET
    YAML
  end

  def full_template_yaml
    <<~YAML
      id: full-template
      info:
        name: Full template
        description: Short description.
        impact: Full impact description.
        remediation: Apply the fix.
        reference:
          - https://example.com/1
          - https://example.com/2
        classification:
          cvss-score: 7.5
          cve-id: CVE-2024-0001
        metadata:
          verified: true
          vendor: acme
      http:
        - method: GET
    YAML
  end

  def commit(date, message)
    env = {
      'GIT_AUTHOR_DATE' => date,
      'GIT_COMMITTER_DATE' => date
    }
    _, error, status = Open3.capture3(env, 'git', '-C', @repository, 'add', '.')
    raise error unless status.success?

    _, error, status = Open3.capture3(env, 'git', '-C', @repository, 'commit', '-m', message)
    raise error unless status.success?
  end

  def write_template(rel_path, yaml)
    path = File.join(@templates, rel_path)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, yaml)
    path
  end

  def run_git(repository, *args)
    _, error, status = Open3.capture3('git', '-C', repository, *args)
    raise error unless status.success?
  end
end
