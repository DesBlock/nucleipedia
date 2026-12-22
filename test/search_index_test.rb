# frozen_string_literal: true

require 'fileutils'
require 'minitest/autorun'
require 'open3'
require 'tmpdir'

require_relative '../scripts/build_search_index'

# Shared harness for the index builder tests: a throwaway git repository
# plus the write/commit/tag helpers the test classes drive it with.
module SearchIndexTestSupport
  def setup
    @workspace = Dir.mktmpdir('nucleipedia-test-', File.expand_path('..', __dir__))
    @repository = File.join(@workspace, 'upstream')
    FileUtils.mkdir_p(@repository)
    run_git(@repository, 'init', '--quiet')
    run_git(@repository, 'config', 'user.name', 'Test')
    run_git(@repository, 'config', 'user.email', 'test@example.com')
  end

  def teardown
    FileUtils.remove_entry(@workspace)
  end

  def write_in_repo(rel_path, yaml)
    path = File.join(@repository, rel_path)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, yaml)
    path
  end

  def move_in_repo(from, to)
    FileUtils.mkdir_p(File.dirname(File.join(@repository, to)))
    run_git(@repository, 'mv', from, to)
  end

  def tag(name)
    run_git(@repository, 'tag', name)
  end

  def template_yaml
    <<~YAML
      id: test-template
      info:
        name: Template
      http:
        - method: GET
    YAML
  end

  def empty_history
    SearchIndex::History.new(dates: {}, commits: {}, origins: {},
                             readded: Set.new, vacated: Set.new)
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

  def run_git(repository, *args)
    _, error, status = Open3.capture3('git', '-C', repository, *args)
    raise error unless status.success?
  end
end

class SearchIndexTest < Minitest::Test
  include SearchIndexTestSupport

  def test_build_tracks_original_addition_across_rename_without_updated_date
    write_in_repo('legacy/template.yaml', template_yaml)
    commit('2024-01-10T12:00:00Z', 'add template')

    move_in_repo('legacy/template.yaml', 'http/template.yaml')
    commit('2024-02-10T12:00:00Z', 'move template')

    write_in_repo('http/template.yaml', template_yaml.sub('Template', 'Updated template'))
    commit('2024-03-10T12:00:00Z', 'update template')

    template = SearchIndex.build(@repository).first

    assert_equal '2024-01-10T12:00:00Z', template['added_at']
    refute template.key?('updated_at')
  end

  def test_build_normalizes_commit_dates_to_utc
    write_in_repo('http/offset.yaml', template_yaml)
    # 17:30 at +05:30 is 12:00 UTC; %cI keeps the committer's local offset,
    # so the index must normalize it or string sorting interleaves offsets.
    commit('2024-01-10T17:30:00+05:30', 'add template')

    template = SearchIndex.build(@repository).first

    assert_equal '2024-01-10T12:00:00Z', template['added_at']
  end

  def test_missing_bulk_history_falls_back_and_skips_only_templates_without_history
    write_in_repo('http/tracked.yaml', template_yaml)
    commit('2024-04-10T12:00:00Z', 'add tracked template')
    # Left uncommitted: no Git history can place it, so it is skipped with a
    # warning while the tracked template still resolves via the fallback.
    write_in_repo('http/missing.yaml', template_yaml.sub('test-template', 'missing-template'))

    templates = nil
    _stdout, stderr = capture_io do
      templates = SearchIndex.build(@repository, history: empty_history)
    end

    assert_equal(['http/tracked.yaml'], templates.map { |template| template['path'] })
    assert_equal '2024-04-10T12:00:00Z', templates.first['added_at']
    refute templates.first.key?('updated_at')
    assert_includes stderr, 'Skipping template with no Git history: http/missing.yaml'
  end

  def test_parse_indexes_non_info_top_level_fields
    index_path = write_in_repo('http/vars.yaml', <<~YAML)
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

    template = SearchIndex.parse(@repository, index_path)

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
    index_path = write_in_repo('javascript/engine.yaml', <<~YAML)
      id: js-template
      info:
        name: JavaScript template
      javascript:
        - engine: duktape
          inline: |
            function main() { }
    YAML

    template = SearchIndex.parse(@repository, index_path)

    assert_equal ['javascript'], template['types']
    assert_match(/engine: duktape/, template['request-blocks'])
    # javascript is a request type, so it never lands in the settings YAML.
    refute_includes template['top-level'], 'javascript'
  end

  def test_parse_indexes_request_blocks_for_protocol_templates
    index_path = write_in_repo('dns/query.yaml', <<~YAML)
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

    template = SearchIndex.parse(@repository, index_path)

    assert_equal ['dns'], template['types']
    assert_match(/type: NS/, template['request-blocks'])
    assert_includes template['request-blocks'], 'ns1'
    # Request blocks get their own row, so they stay out of the settings YAML.
    assert_empty template['top-level']
  end

  def test_parse_indexes_full_info_fields
    index_path = write_in_repo('http/full.yaml', full_template_yaml)

    template = SearchIndex.parse(@repository, index_path)

    assert_equal 'Full impact description.', template['impact']
    assert_equal 'Apply the fix.', template['remediation']
    assert_equal({ 'cve-id' => 'CVE-2024-0001', 'cvss-score' => '7.5' },
                 template['classification'])
    assert_equal({ 'verified' => 'true', 'vendor' => 'acme' }, template['metadata'])
    assert_equal ['https://example.com/1', 'https://example.com/2'], template['refs']
  end

  private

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
end

# The release-mapping feature (Releases module): which upstream release
# first shipped each template, across renames, deletes, and odd tag naming.
class FirstReleaseTest < Minitest::Test
  include SearchIndexTestSupport

  def test_build_reports_the_first_release_containing_each_template
    write_in_repo('http/early.yaml', template_yaml)
    commit('2024-01-10T12:00:00Z', 'add early template')
    tag('v1.0.0')

    write_in_repo('http/middle.yaml', template_yaml.sub('test-template', 'middle-template'))
    commit('2024-02-10T12:00:00Z', 'add middle template')
    tag('v2.0.0')

    write_in_repo('http/late.yaml', template_yaml.sub('test-template', 'late-template'))
    commit('2024-03-10T12:00:00Z', 'add late template') # after the newest tag

    templates = SearchIndex.build(@repository)
    by_path = releases_by_path(templates)

    assert_equal({ 'http/early.yaml' => 'v1.0.0',
                   'http/middle.yaml' => 'v2.0.0',
                   'http/late.yaml' => nil }, by_path)
  end

  def test_first_release_follows_a_renamed_template_to_its_original_path
    write_in_repo('legacy/old.yaml', template_yaml)
    commit('2024-01-10T12:00:00Z', 'add template')
    tag('v1.0.0')

    move_in_repo('legacy/old.yaml', 'http/new.yaml')
    commit('2024-02-10T12:00:00Z', 'move template')
    tag('v2.0.0')

    template = SearchIndex.build(@repository).first

    # The rename must not push the first release to the tag that contains the
    # new path: the template itself shipped in v1.0.0.
    assert_equal 'v1.0.0', template['first_release']
    assert_equal '2024-01-10T12:00:00Z', template['added_at']
  end

  def test_fresh_add_at_a_renamed_path_resets_its_carried_origin
    write_in_repo('files/x.yaml', template_yaml)
    commit('2024-01-10T12:00:00Z', 'add x')
    move_in_repo('files/x.yaml', 'mid/x.yaml')
    commit('2024-01-20T12:00:00Z', 'move x')
    tag('v1.0.0')

    # A side branch that never saw the rename adds mid/x with different
    # content; -X theirs resolves the add/add cleanly and keeps the side
    # commit reachable, so the bulk log reports an A at a path a rename had
    # moved an origin onto — files/x.yaml, which no tagged tree contains.
    # The fresh add must reset that stale origin to the path it added.
    run_git(@repository, 'checkout', '-qb', 'side', 'HEAD~1')
    write_in_repo('mid/x.yaml', template_yaml.sub('test-template', 'side-template'))
    commit('2024-01-25T12:00:00Z', 'add mid/x on side branch')
    run_git(@repository, 'checkout', '-q', '-')
    run_git(@repository, 'merge', '-q', '-X', 'theirs', 'side', '-m', 'merge side branch')

    move_in_repo('mid/x.yaml', 'http/x.yaml')
    commit('2024-02-10T12:00:00Z', 'move x to http')
    tag('v2.0.0')

    template = SearchIndex.build(@repository).first

    # Without the reset the origin stays files/x.yaml (in no tagged tree) and
    # the lookup falls through to the current path's tag, v2.0.0; the reset
    # origin resolves to the release that first shipped the mid/x era.
    assert_equal 'v1.0.0', template['first_release']
  end

  def test_first_release_uses_the_readdition_commit_after_a_delete
    write_in_repo('http/reused.yaml', template_yaml)
    commit('2024-01-10T12:00:00Z', 'add template')
    tag('v1.0.0')

    run_git(@repository, 'rm', '-q', 'http/reused.yaml')
    commit('2024-02-10T12:00:00Z', 'remove template')

    write_in_repo('http/reused.yaml', template_yaml.sub('Template', 'Readded template'))
    commit('2024-03-10T12:00:00Z', 're-add template')
    tag('v2.0.0')

    template = SearchIndex.build(@repository).first

    # The path also existed before the delete, so a path-only lookup would
    # report v1.0.0; the re-adding commit must win.
    assert_equal 'v2.0.0', template['first_release']
  end

  def test_release_tags_sort_numerically_even_without_a_v_prefix
    write_in_repo('http/a.yaml', template_yaml)
    commit('2024-01-10T12:00:00Z', 'add a')
    tag('v1.0.0')

    write_in_repo('http/b.yaml', template_yaml.sub('test-template', 'b-template'))
    commit('2024-02-10T12:00:00Z', 'add b')
    tag('1.2.0') # upstream-style stray tag without the v prefix

    write_in_repo('http/c.yaml', template_yaml.sub('test-template', 'c-template'))
    commit('2024-03-10T12:00:00Z', 'add c')
    tag('v1.2.0')

    templates = SearchIndex.build(@repository)
    by_path = releases_by_path(templates)

    assert_equal({ 'http/a.yaml' => 'v1.0.0',
                   'http/b.yaml' => '1.2.0',
                   'http/c.yaml' => 'v1.2.0' }, by_path)
  end

  def test_summary_keys_lead_with_the_newest_shipped_release
    write_in_repo('http/a.yaml', template_yaml)
    commit('2024-01-10T12:00:00Z', 'add a')
    tag('9.9.9') # plain string tag order would rank 9.9.9 above 10.0.0

    write_in_repo('http/b.yaml', template_yaml.sub('test-template', 'b-template'))
    commit('2024-02-10T12:00:00Z', 'add b')
    tag('v10.0.0')

    templates = SearchIndex.build(@repository)
    keys = SearchIndex::Releases.summary_keys(
      SearchIndex::Releases.release_order(@repository), templates
    )

    assert_equal 'v10.0.0', keys['latest_release']
    assert_equal SearchIndex::Releases.tag_url('v10.0.0'), keys['latest_release_url']
    assert_equal ['v10.0.0', '9.9.9'], keys['releases']
  end

  def test_summary_keys_skip_a_newest_tag_that_shipped_nothing
    write_in_repo('http/a.yaml', template_yaml)
    commit('2024-01-10T12:00:00Z', 'add a')
    tag('v1.0.0')
    tag('v2.0.0') # newest tag on the same tree: it ships no template of its own

    templates = SearchIndex.build(@repository)
    keys = SearchIndex::Releases.summary_keys(
      SearchIndex::Releases.release_order(@repository), templates
    )

    # The summary row's release must stay filterable: "latest" names the
    # newest shipped release, not the raw newest tag.
    assert_equal 'v1.0.0', keys['latest_release']
    assert_equal ['v1.0.0'], keys['releases']
  end

  def test_summary_keys_without_tags
    write_in_repo('http/a.yaml', template_yaml)
    commit('2024-01-10T12:00:00Z', 'add a')

    keys = SearchIndex::Releases.summary_keys([], SearchIndex.build(@repository))

    assert_nil keys['latest_release']
    assert_nil keys['latest_release_url']
    assert_empty keys['releases']
  end

  def test_shipped_releases_list_shipped_tags_newest_first
    write_in_repo('http/a.yaml', template_yaml)
    commit('2024-01-10T12:00:00Z', 'add a')
    tag('v1.0.0')
    tag('v2.0.0') # same tree as v1.0.0: it ships no template of its own

    write_in_repo('http/b.yaml', template_yaml.sub('test-template', 'b-template'))
    commit('2024-02-10T12:00:00Z', 'add b')
    tag('v10.0.0')

    templates = SearchIndex.build(@repository)
    tags = SearchIndex::Releases.release_order(@repository)

    assert_equal ['v10.0.0', 'v1.0.0'], SearchIndex::Releases.shipped(tags, templates)
  end

  def test_shipped_releases_without_tags_is_empty
    write_in_repo('http/a.yaml', template_yaml)
    commit('2024-01-10T12:00:00Z', 'add a')

    assert_empty SearchIndex::Releases.shipped([], SearchIndex.build(@repository))
  end

  private

  def releases_by_path(templates)
    templates.to_h { |template| [template['path'], template['first_release']] }
  end
end
