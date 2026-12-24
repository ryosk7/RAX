# frozen_string_literal: true

require "test_helper"

module RWS
  # The session's code is built to become part of Ruby (D-0029, docs/design/rws-design.md 2.1): it never loads what
  # agents need, and names no agent.
  class LayersTest < Minitest::Test
    ROOT = File.expand_path("../..", __dir__)
    CORE = Dir[File.join(ROOT, "core/**/*.rb")].sort.freeze
    AGENT_FILES = Dir[File.join(ROOT, "agents/lib/rws/**/*.rb")].map { File.basename(_1, ".rb") }.freeze

    def test_the_core_never_loads_an_agent_file
      refute_empty AGENT_FILES
      CORE.each do |path|
        File.read(path).scan(/require(?:_relative)?\s*\(?\s*["']([^"']+)["']/).flatten.each do |feature|
          refute_includes AGENT_FILES, File.basename(feature), "#{path} requires #{feature}"
          refute_match(%r{agents/}, feature, "#{path} requires #{feature}")
        end
      end
    end

    # The session's tests, which go with the gem, run it through its own command and load nothing of the agents.
    def test_the_core_tests_never_reach_the_agents
      tests = Dir[File.join(ROOT, "test/{core,guest,containment,support}/**/*.rb")] + [File.join(ROOT, "test/test_helper.rb")]
      refute_empty tests
      (tests.sort - [__FILE__]).each do |path|
        source = File.read(path)
        refute_match(%r{bin/rws|agents/lib}, source, path)
        source.scan(/require(?:_relative)?\s*\(?\s*["']([^"']+)["']/).flatten.each do |feature|
          refute_includes AGENT_FILES, File.basename(feature), "#{path} requires #{feature}"
        end
      end
    end

    def test_the_core_names_no_agent
      CORE.each do |path|
        File.foreach(path).with_index(1) do |line, n|
          refute_match(/claude|codex|antigravity/i, line, "#{path}:#{n}")
        end
      end
    end
  end
end
