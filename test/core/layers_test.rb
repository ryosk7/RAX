# frozen_string_literal: true

require "test_helper"

module Rax
  # The session's code is built to become part of Ruby (D-0029, docs/design/ruby-feature.md 2): it never loads what
  # agents need, and names no agent.
  class LayersTest < Minitest::Test
    ROOT = File.expand_path("../..", __dir__)
    CORE = Dir[File.join(ROOT, "core/**/*.rb")].sort.freeze
    AGENT_FILES = Dir[File.join(ROOT, "agents/lib/rax/*.rb")].map { File.basename(_1, ".rb") }.freeze

    def test_the_core_never_loads_an_agent_file
      refute_empty AGENT_FILES
      CORE.each do |path|
        File.read(path).scan(/require(?:_relative)?\s*\(?\s*["']([^"']+)["']/).flatten.each do |feature|
          refute_includes AGENT_FILES, File.basename(feature), "#{path} requires #{feature}"
          refute_match(%r{agents/}, feature, "#{path} requires #{feature}")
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
