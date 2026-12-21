# frozen_string_literal: true

require "minitest/autorun"
require "tmpdir"
require "fileutils"
require "rax/map"

module Rax
  class MapTest < Minitest::Test
    def setup
      @project = Dir.mktmpdir("rax-map-")
      FileUtils.mkdir_p(File.join(@project, "lib"))
      FileUtils.mkdir_p(File.join(@project, "test"))
      File.write(File.join(@project, "lib", "cart.rb"), <<~RUBY)
        module Shop
          class Cart < Base
            LIMIT = 3
            attr_reader :items

            def initialize = @items = []

            def add(name, price)
              @items << [name, price]
            end
          end
        end
      RUBY
      File.write(File.join(@project, "test", "cart_test.rb"), "class CartTest\n  def test_a = 1\n  def test_b = 2\nend\n")
    end

    def teardown = FileUtils.rm_rf(@project)

    def test_the_map_names_each_definition_with_its_lines
      text = Map.text(@project)
      assert_equal <<~MAP.chomp, text.lines.drop(1).join
        lib/cart.rb (12 lines)
          L1-12 module Shop
            L2-11 class Cart < Base
              L3 LIMIT = 3
              L4 attr_reader :items
              L6 def initialize = @items = []
              L8-10 def add(name, price)
        tests: test/cart_test.rb (2 tests)
      MAP
    end

    def test_a_map_over_its_cap_keeps_classes_then_files
      full = Map.text(@project).bytesize
      classes = Map.text(@project, cap: full - 1)
      assert_includes classes, "class Cart < Base"
      refute_includes classes, "def add"
      files = Map.text(@project, cap: classes.bytesize - 1)
      assert_includes files, "lib/cart.rb (12 lines)"
      refute_includes files, "class Cart"
    end

    def test_no_ruby_no_map
      FileUtils.rm_rf(Dir.glob(File.join(@project, "*")))
      assert_equal "", Map.text(@project)
    end
  end
end
