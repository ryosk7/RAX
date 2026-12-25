# frozen_string_literal: true

require_relative "core/lib/rws/version"

Gem::Specification.new do |s|
  s.name = "rws"
  s.version = RWS::VERSION
  s.authors = ["Ryosuke Uchida"]
  s.summary = "A persistent, contained Ruby session for coding agents"
  s.description = "Gives coding agents (Claude Code, Codex, any agent with a shell) one command that runs Ruby in a persistent " \
                  "session per project, in a restricted Ruby::Box. Needs a CRuby built with rws's patches: the gem has the script " \
                  "that builds it. Experimental."
  s.homepage = "https://github.com/ryosk7/rws"
  s.license = "MIT"
  s.required_ruby_version = ">= 3.3"
  s.files = Dir.chdir(__dir__) { Dir["{agents,core,exe}/**/*", "bin/rws", "box/{README.md,build-ruby}", "docs/design/rws-design.md", "README.md", "LICENSE"] }
               .select { File.file?(File.join(__dir__, _1)) }.sort
  s.bindir = "exe"
  s.executables = ["rws"]
  s.require_paths = ["core/lib", "agents/lib"]
  s.metadata = { "source_code_uri" => s.homepage, "bug_tracker_uri" => "#{s.homepage}/issues",
                 "allowed_push_host" => "https://rubygems.org", "rubygems_mfa_required" => "true" }
end
