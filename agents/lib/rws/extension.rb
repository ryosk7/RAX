# frozen_string_literal: true

# The extension of the rws command that agents need (core/lib/rws/cli.rb loads it): it adds `setup` and `hook`, and
# prints `rws ruby`'s results for a model. Layer 2 never loads anything else of agents/lib.
require "rws/agent/commands"

RWS::Agent::Commands.install
