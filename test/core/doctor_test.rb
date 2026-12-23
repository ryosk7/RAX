# frozen_string_literal: true

require "test_helper"
require "stringio"
require "rax/doctor"
require "support/guest_helper"

module Rax
  # rax doctor (design 10.1, 13).
  class DoctorTest < Minitest::Test
    include GuestHelper

    def setup
      make_dirs
      @home = File.join(@root, "home")
    end

    def teardown = remove_dirs

    def test_doctor_passes_here
      out = StringIO.new
      assert_equal 0, Doctor.run(out: out, env: { "RAX_HOME" => @home }), out.string
      assert_match(/^ok   contained test turn: \["4\.0\.10", "ok", "Errno::E[A-Z]+"\]/, out.string)
    end

    def test_doctor_names_a_missing_requirement
      out = StringIO.new
      missing = -> { raise ContainmentUnavailable, "this Ruby has no restricted Ruby::Box" }
      assert_equal 1, Doctor.run(out: out, env: { "RAX_HOME" => @home }, check_box: missing)
      assert_match(/^FAIL containment: this Ruby has no restricted Ruby::Box/, out.string)
      refute_match(/contained test turn/, out.string)
    end
  end
end
