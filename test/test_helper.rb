# frozen_string_literal: true

require "minitest/autorun"

# The first guest moves STDOUT and STDERR to the pipes it drains (RWS::Guest.stdio), and STDOUT is the object
# $stdout names, which Minitest reports to: report to a copy of the original instead.
$stdout = STDOUT.dup.tap { _1.sync = true }
require "rws/canonical_json"
require "net/http"

# Tests never reach the network (AGENTS.md): any Net::HTTP connection to a
# host other than loopback fails the test run loudly.
module RaxNoNetwork
  LOOPBACK = %w[127.0.0.1 ::1 localhost].freeze

  def connect
    [address, conn_address].each do |host|
      raise "test tried to reach #{host}: tests must not use the network" unless LOOPBACK.include?(host)
    end

    super
  end
end
Net::HTTP.prepend(RaxNoNetwork)
