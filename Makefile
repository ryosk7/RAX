# Single verification entrypoint (design 13): check the pinned
# Ruby version, then run every test under test/ in one process with
# warnings enabled, on the Ruby built from the rax-box branch with
# Ruby::Box on (rax-next 4): the guest is a restricted box of the
# process, and RAX refuses to run it on a Ruby without one.
#
# BOX_RUBY is the ruby box/build-ruby installs; `make verify BOX_RUBY=...`
# overrides it. RUBY, the stock Ruby of the pin, runs the escape suite's
# host side.

PIN := $(shell cat .ruby-version)
RUBY ?= $(or $(shell command -v ruby 2>/dev/null),$(HOME)/.local/share/rv/rubies/ruby-$(PIN)/bin/ruby)
BOX_RUBY ?= $(HOME)/dev/cruby/install/bin/ruby

.PHONY: verify

verify:
	$(BOX_RUBY) -e 'v = File.read(".ruby-version").strip; abort("need Ruby #{v}, got #{RUBY_VERSION}") unless RUBY_VERSION == v'
	RUBY_BOX=1 $(BOX_RUBY) -W -W:no-experimental -Itest -Icore/lib -Iagents/lib -e 'Dir["test/**/*_test.rb"].sort.each { |f| require_relative f }'

# The Ruby::Box escape suite (docs/design/rax-next.md 8, step 1): runs probes in a restricted box of the Ruby built
# from the rax-box branch (box/build-ruby). It is not part of verify: on stock 4.0.10 every test fails, and the
# patches B1-B5 turn it green.

.PHONY: box-escapes

box-escapes:
	RAX_BOX_RUBY=$(BOX_RUBY) $(RUBY) -W box/escape_test.rb
