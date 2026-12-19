# Single verification entrypoint (design 13): check the pinned
# Ruby version, then run every test under test/ in one process with
# warnings enabled.
#
# Ruby resolution: the `ruby` on PATH when there is one, otherwise the
# rv-installed Ruby of the pin (the pipeline's PATH has no ruby; it is the
# only Ruby on the host). `make verify RUBY=...` overrides it.

PIN := $(shell cat .ruby-version)
RUBY ?= $(or $(shell command -v ruby 2>/dev/null),$(HOME)/.local/share/rv/rubies/ruby-$(PIN)/bin/ruby)

.PHONY: verify

verify:
	$(RUBY) -e 'v = File.read(".ruby-version").strip; abort("need Ruby #{v}, got #{RUBY_VERSION}") unless RUBY_VERSION == v'
	$(RUBY) -W -Itest -Icore/lib -e 'Dir["test/**/*_test.rb"].sort.each { |f| require_relative f }'

# The Ruby::Box escape suite (docs/design/rax-next.md 8, step 1): runs probes in a restricted box of the Ruby built
# from the rax-box branch (box/build-ruby). It is not part of verify: on stock 4.0.10 every test fails, and the
# patches B1-B5 turn it green.
BOX_RUBY ?= $(HOME)/dev/cruby/install/bin/ruby

.PHONY: box-escapes

box-escapes:
	RAX_BOX_RUBY=$(BOX_RUBY) $(RUBY) -W box/escape_test.rb
