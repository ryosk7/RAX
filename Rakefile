# frozen_string_literal: true

# `rake test` checks the pinned Ruby version, then runs every test under test/ in one process with warnings on, on
# the Ruby built from the rws-master branch with Ruby::Box on: the guest is a restricted box of the process, and rws
# refuses to run it on a Ruby without one. `rake box_escapes` runs the escape suite's host side on it, with boxes off;
# it is not part of `rake test`, as on a Ruby without the box patches every test of it fails.
#
# BOX_RUBY is the ruby box/build-ruby installs (`rake test BOX_RUBY=...` points at another build); it is also the
# RWS_RUBY of the bin/rws the tests run.

BOX_RUBY = ENV.fetch("BOX_RUBY", File.expand_path("~/dev/cruby/install/bin/ruby"))

task default: :test

desc "Check the Ruby pin and run every test on the box Ruby"
task :test do
  sh BOX_RUBY, "-e", 'v = File.read(".ruby-version").strip; abort("need Ruby #{v}, got #{RUBY_VERSION}") unless RUBY_VERSION == v'
  sh({ "RWS_RUBY" => BOX_RUBY, "RUBY_BOX" => "1" }, BOX_RUBY, "-W", "-W:no-experimental", "-Itest", "-Icore/lib",
     "-Iagents/lib", "-e", 'Dir["test/**/*_test.rb"].sort.each { |f| require_relative f }')
end

desc "Run the Ruby::Box escape suite on the box Ruby"
task :box_escapes do
  sh({ "RWS_BOX_RUBY" => BOX_RUBY }, BOX_RUBY, "-W", "box/escape_test.rb")
end
