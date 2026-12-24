# frozen_string_literal: true

# What a restricted box sees of the installed gems' files, for a failed CI job: each check from the host and from
# inside the box, with the error it raised. Run with RUBY_BOX=1 and the box Ruby.
require "rubygems"
spec = Gem::Specification.find_by_name("bigdecimal")
paths = {
  "gem dir" => spec.gem_dir, "spec file" => spec.loaded_from, "build_complete" => spec.gem_build_complete_path,
  "extension dir" => spec.extension_dir,
}
puts "Gem.path: #{Gem.path.inspect}"
probe = lambda do |path|
  %i[exist? file? directory? stat read].to_h do |op|
    [op, begin
      r = op == :read ? File.read(path, 20).inspect : (op == :stat ? File.stat(path).mode.to_s(8) : File.public_send(op, path))
      r
    rescue SystemCallError, SecurityError, IOError => e
      "#{e.class}: #{e.message}"
    end]
  end
end
paths.each { |name, path| puts "host #{name} #{path}: #{probe.(path).inspect}" }
box = Ruby::Box.new(project: Dir.pwd, cpu_seconds: 10, memory_bytes: 1 << 28)
paths.each do |name, path|
  r = box.eval(<<~RUBY)
    %i[exist? file? directory? stat read children].to_h do |op|
      [op.to_s, begin
        p = #{path.dump}
        case op
        when :read then File.read(p, 20).inspect
        when :stat then File.stat(p).mode.to_s(8)
        when :children then Dir.children(p).first(5).inspect
        else File.public_send(op, p).inspect
        end
      rescue SystemCallError, SecurityError, IOError => e
        "\#{e.class}: \#{e.message}"
      end]
    end
  RUBY
  puts "box  #{name}: #{r.inspect}"
end
puts "box  require bigdecimal: " + box.eval('begin; require "bigdecimal"; "ok"; rescue Exception => e; "#{e.class}: #{e.message} #{e.backtrace&.first(3)}"; end')
