# frozen_string_literal: true

require "test_helper"
require "open3"
require "support/guest_helper"
require "rws/version"

module RWS
  module Agent
    # The gem as a person gets it: built, installed into an empty place, and run through the command RubyGems makes.
    class GemTest < Minitest::Test
      include GuestHelper

      ROOT = File.expand_path("../..", __dir__)
      GEM = File.join(RbConfig::CONFIG["bindir"], "gem")

      def setup
        make_dirs
        Dir.mkdir(File.join(@project, ".git"))
        @gems = File.join(@root, "gems")
        @env = { "GEM_HOME" => @gems, "GEM_PATH" => @gems, "RUBY_BOX" => nil, "RUBYOPT" => nil, "HOME" => @root, "CLAUDE_CONFIG_DIR" => nil,
                 "RWS_HOME" => File.join(@root, "home"), "RWS_RUBY" => RbConfig.ruby, "PATH" => "#{File.join(@gems, 'bin')}:#{ENV['PATH']}" }
      end

      def teardown = remove_dirs

      def run!(*command, env: {}, dir: @project, stdin: "")
        out, status = Open3.capture2e(@env.merge(env), *command, stdin_data: stdin, chdir: dir)
        assert status.success?, "#{command.first(4)}: #{out}"
        out
      end

      def test_the_installed_gem_runs_sets_up_and_says_where_its_box_ruby_comes_from
        file = File.join(@root, "rws.gem")
        run!(RbConfig.ruby, GEM, "build", "rws.gemspec", "-o", file, dir: ROOT)
        run!(RbConfig.ruby, GEM, "install", "--local", "--no-document", file)
        assert_equal "rws #{VERSION} (Ruby #{RUBY_VERSION})\n", run!("rws", "version")
        assert_match(/^=> 42 \(Integer\)$/, run!("rws", stdin: "x = 41\nx + 1"))
        assert_match(/^=> 41 \(Integer\)$/, run!("rws", "-e", "x"))
        out = run!("rws", "setup", "claude")
        refute_includes out, "on PATH", "the command RubyGems made is rws on PATH"
        gem = File.join(@gems, "gems", "rws-#{VERSION}")
        assert_includes File.read(File.join(@root, ".claude", "settings.json")), "#{gem}/bin/rws hook session-start"

        # On a machine without the box Ruby it says which script builds it, and the script is there.
        out, status = Open3.capture2e(@env.merge("RWS_RUBY" => "/none", "PATH" => "/usr/bin:/bin"), "/bin/sh", File.join(gem, "bin", "rws"), "version")
        refute status.success?
        assert_includes out, "#{gem}/box/build-ruby"
        assert File.executable?(File.join(gem, "box", "build-ruby"))
      ensure
        Open3.capture2e(@env, "rws", "stop", @project) if File.exist?(File.join(@gems, "bin", "rws"))
      end
    end
  end
end
