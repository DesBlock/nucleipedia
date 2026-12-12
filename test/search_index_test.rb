# frozen_string_literal: true

require "fileutils"
require "minitest/autorun"
require "open3"
require "tmpdir"

require_relative "../scripts/build_search_index"

class SearchIndexTest < Minitest::Test
  def setup
    @workspace = Dir.mktmpdir("nucleipedia-test-", File.expand_path("..", __dir__))
    @repository = File.join(@workspace, "upstream")
    @templates = File.join(@workspace, "src_templates")
    FileUtils.mkdir_p(@repository)
    run_git(@repository, "init", "--quiet")
    run_git(@repository, "config", "user.name", "Test")
    run_git(@repository, "config", "user.email", "test@example.com")
  end

  def teardown
    FileUtils.remove_entry(@workspace)
  end

  def test_build_tracks_original_addition_across_rename_and_latest_update
    original_path = File.join(@repository, "legacy", "template.yaml")
    FileUtils.mkdir_p(File.dirname(original_path))
    File.write(original_path, template_yaml)
    commit("2024-01-10T12:00:00Z", "add template")

    current_path = File.join(@repository, "http", "template.yaml")
    FileUtils.mkdir_p(File.dirname(current_path))
    run_git(@repository, "mv", "legacy/template.yaml", "http/template.yaml")
    commit("2024-02-10T12:00:00Z", "move template")

    File.write(current_path, template_yaml.sub("Template", "Updated template"))
    commit("2024-03-10T12:00:00Z", "update template")

    indexed_path = File.join(@templates, "http", "template.yaml")
    FileUtils.mkdir_p(File.dirname(indexed_path))
    FileUtils.cp(current_path, indexed_path)

    template = SearchIndex.build(@templates, @repository).first

    assert_equal "2024-01-10T12:00:00Z", template["added_at"]
    assert_equal "2024-03-10T12:00:00Z", template["updated_at"]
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

  def commit(date, message)
    env = {
      "GIT_AUTHOR_DATE" => date,
      "GIT_COMMITTER_DATE" => date
    }
    output, error, status = Open3.capture3(env, "git", "-C", @repository, "add", ".")
    raise error unless status.success?
    output, error, status = Open3.capture3(env, "git", "-C", @repository, "commit", "-m", message)
    raise error unless status.success?
  end

  def run_git(repository, *args)
    output, error, status = Open3.capture3("git", "-C", repository, *args)
    raise error unless status.success?
    output
  end
end
