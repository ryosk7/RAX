# Single verification entrypoint (design §16, stage S0): check the pinned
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
