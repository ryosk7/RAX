# frozen_string_literal: true

module Rax
  class Guest
    # The macOS launch (design 5.3): sandbox-exec with the deny-default profile the macOS probe measured on
    # macOS 15 and 26 (experiments/macos/RESULTS.md), the project's read rule and scratch at their real paths.
    # macOS cannot bound memory with rlimits, so the host polls the guest's phys_footprint and kills it.
    module Macos
      SANDBOX_EXEC = "/usr/bin/sandbox-exec"
      OTOOL = "/usr/bin/otool"

      Launch = Data.define(:argv, :env, :fds, :handle)

      class Handle
        attr_accessor :pid, :memory

        def initialize = @memory = nil
      end

      PROFILE = <<~'SBPL'
        (version 1)
        (deny default)

        ; Only the Ruby binary may be exec'd (sandbox-exec execs it after entering the sandbox).
        ; process-fork is not allowed: no fork, vfork or posix_spawn children.
        (allow process-exec (literal (param "RUBY_BIN")))
        (allow process-info* (target same-sandbox))
        (allow signal (target same-sandbox))

        ; The Ruby install: read and map executable code.
        (allow file-read* file-map-executable (subpath (param "RUBY_PREFIX")))

        ; System libraries and frameworks for dyld, libSystem and CoreFoundation.
        (allow file-read* file-map-executable
          (subpath "/usr/lib")
          (subpath "/System/Library/Frameworks")
          (subpath "/System/Library/PrivateFrameworks")
          (subpath "/System/Library/SubFrameworks")
          (subpath "/Library/Apple/usr/lib")
          (subpath "/Library/Apple/System/Library/Frameworks")
          (subpath "/Library/Apple/System/Library/PrivateFrameworks")
          (subpath "/System/Volumes/Preboot/Cryptexes/OS"))

        ; Path resolution: metadata of the root and of standard symlinks only.
        (allow file-read-metadata
          (literal "/") (literal "/etc") (literal "/tmp") (literal "/var")
          (literal "/private") (literal "/private/var") (literal "/System") (literal "/System/Volumes"))
        (allow file-read* (literal "/System/Library/CoreServices/SystemVersion.plist"))
        ; dyld opens "/" itself while locating the shared cache (measured on GitHub's macOS 15 and 26 runners).
        (allow file-read-data (literal "/"))

        ; Time zones.
        (allow file-read* (subpath "/usr/share/zoneinfo") (subpath "/private/var/db/timezone")
          (literal "/private/etc/localtime"))

        ; Devices.
        (allow file-read* file-write-data (literal "/dev/null"))
        (allow file-read* (literal "/dev/urandom") (literal "/dev/random"))

        ; The driver, the project (read-only), scratch and the project's .rax (read-write).
        (allow file-read* (subpath (param "DRIVER_DIR")))
        (allow file-read* (subpath (param "PROJECT_DIR")))
        (allow file-read* file-write* (subpath (param "SCRATCH_DIR")))
        (allow file-read* file-write* (subpath (param "KNOWLEDGE_DIR")))

        ; sysctls libSystem and Ruby read at start (no hostname, no process table, no routing).
        (allow sysctl-read
          (sysctl-name "hw.activecpu") (sysctl-name "hw.byteorder") (sysctl-name "hw.cachelinesize_compat")
          (sysctl-name "hw.cpufamily") (sysctl-name "hw.cputype") (sysctl-name "hw.logicalcpu")
          (sysctl-name "hw.logicalcpu_max") (sysctl-name "hw.machine") (sysctl-name "hw.memsize")
          (sysctl-name "hw.ncpu") (sysctl-name "hw.nperflevels") (sysctl-name "hw.pagesize")
          (sysctl-name "hw.pagesize_compat") (sysctl-name "hw.physicalcpu") (sysctl-name "hw.physicalcpu_max")
          (sysctl-name-prefix "hw.optional.") (sysctl-name-prefix "hw.perflevel")
          (sysctl-name "kern.argmax") (sysctl-name "kern.maxfilesperproc") (sysctl-name "kern.osproductversion")
          (sysctl-name "kern.osrelease") (sysctl-name "kern.ostype") (sysctl-name "kern.osvariant_status")
          (sysctl-name "kern.osversion") (sysctl-name "kern.secure_kernel") (sysctl-name "kern.usrstack64")
          (sysctl-name "kern.version") (sysctl-name "sysctl.proc_cputype"))

        ; Not allowed (by deny default): network*, system-socket, mach-lookup, lsopen, appleevent-send,
        ; file-mount, ipc-posix-*, iokit-*, user-preference-*, pseudo-tty, file-ioctl, sysctl-write,
        ; process-fork, mach-priv-task-port.
      SBPL

      # fcntls that change files through read-only descriptors; kept last, because later rules win.
      PROFILE_TAIL = "(deny system-fcntl (fcntl-command 80 110))\n"

      def self.check!
        return if File.executable?(SANDBOX_EXEC)

        raise ContainmentUnavailable, "the macOS guest needs #{SANDBOX_EXEC}, which this macOS does not have"
      end

      def self.launch(spec, driver_args)
        ruby = spec.ruby
        argv = [
          SANDBOX_EXEC, "-p", profile(spec),
          "-D", "RUBY_BIN=#{ruby.ruby}", "-D", "RUBY_PREFIX=#{ruby.prefix}",
          "-D", "DRIVER_DIR=#{File.dirname(DRIVER)}", "-D", "PROJECT_DIR=#{spec.project}",
          "-D", "SCRATCH_DIR=#{spec.scratch}", "-D", "KNOWLEDGE_DIR=#{spec.knowledge || spec.scratch}",
          "--", ruby.ruby, *driver_args
        ]
        env = { "HOME" => spec.scratch, "TMPDIR" => spec.scratch, "PATH" => "/usr/bin:/bin", "LANG" => "C.UTF-8" }
        env["TZ"] = ENV["TZ"] if ENV["TZ"]
        Launch.new(argv: argv, env: env, fds: {}, handle: Handle.new)
      end

      def self.guest_path(_spec, path) = path

      def self.sb_str(path)
        raise ContainmentUnavailable, "a path with a double quote or backslash: #{path}" if path.match?(/["\\]/)

        %("#{path}")
      end

      def self.ancestors(path)
        parts = path.split("/").reject(&:empty?)
        (0...parts.size).map { |i| "/" + parts[0, i].join("/") }.uniq
      end

      # The profile with the generated parts: metadata of every path component dyld walks (the allowed roots
      # and each linked dylib, symlinks included), and read access to the directories of linked dylibs.
      def self.profile(spec)
        dirs, linked = dylibs(spec.ruby)
        roots = [spec.ruby.prefix, File.dirname(DRIVER), spec.project, spec.scratch, spec.iseq].compact + dirs
        meta = (roots.flat_map { ancestors(_1) } + linked.flat_map { ancestors(_1) + [_1] }).uniq - ["/"]
        extra = []
        extra << "(allow file-read-metadata #{meta.map { "(literal #{sb_str(_1)})" }.join(' ')})" unless meta.empty?
        extra << "(allow file-read* file-map-executable #{dirs.map { "(subpath #{sb_str(_1)})" }.join(' ')})" unless dirs.empty?
        extra << "(allow file-read* (subpath #{sb_str(spec.iseq)}))" if spec.iseq
        PROFILE + extra.join("\n") + "\n" + PROFILE_TAIL
      end

      # Directories of the non-system dylibs the Ruby install links against, and the paths dyld resolves.
      def self.dylibs(ruby)
        @dylibs ||= {}
        @dylibs[ruby.prefix] ||= begin
          dirs = []
          linked = []
          if File.executable?(OTOOL)
            bins = [ruby.ruby] + Dir.glob(File.join(ruby.prefix, "lib", "**", "*.{dylib,bundle}"))
            bins.each do |b|
              IO.popen([OTOOL, "-L", b], err: File::NULL, &:read).to_s.each_line.drop(1).each do |l|
                path = l.strip.split(" (").first
                next if path.nil? || path.start_with?("/usr/lib/", "/System/", "@")
                next unless File.exist?(path)

                dirs << File.dirname(File.realpath(path))
                linked << path
              end
            end
          end
          [dirs.uniq.reject { _1 == ruby.prefix || _1.start_with?(ruby.prefix + "/") }, linked.uniq]
        end
      end

      def self.started(handle, pid)
        handle.pid = pid
      end

      # The guest checks itself: writes to the project and outside scratch are denied, scratch is writable.
      def self.verify_boot(boot, _handle, spec)
        c = boot["containment"]
        return ["no self-report"] unless c.is_a?(Hash)

        problems = []
        problems << "the project is writable" if c["write_project"] == "allowed"
        problems << "the outside of scratch is writable" if c["write_outside"] == "allowed"
        problems << "scratch is not writable (#{c['write_scratch']})" unless c["write_scratch"] == "allowed"
        if spec.knowledge && c["write_knowledge"] != "allowed"
          problems << ".rax is not writable (#{c['write_knowledge']})"
        end
        problems << "the guest runs Ruby #{boot['ruby'].inspect}" unless boot["ruby"] == spec.ruby.version
        problems
      end

      # Memory in bytes: phys_footprint through proc_pid_rusage (it counts compressed memory, unlike RSS),
      # or RSS from ps when Fiddle is not available.
      FOOTPRINT =
        begin
          require "fiddle"
          fn = Fiddle::Function.new(Fiddle::Handle::DEFAULT["proc_pid_rusage"],
                                    [Fiddle::TYPE_INT, Fiddle::TYPE_INT, Fiddle::TYPE_VOIDP], Fiddle::TYPE_INT)
          lambda do |pid|
            buf = Fiddle::Pointer.malloc(512, Fiddle::RUBY_FREE)
            next nil unless fn.call(pid, 2, buf).zero? # RUSAGE_INFO_V2

            buf[72, 8].unpack1("Q<") # ri_phys_footprint: after uuid[16] and 7 uint64 fields
          end
        rescue LoadError, NameError, StandardError
          nil
        end

      def self.memory(pid)
        return FOOTPRINT.call(pid) if FOOTPRINT

        v = IO.popen(["ps", "-o", "rss=", "-p", pid.to_s], err: File::NULL, &:read).strip
        v.empty? ? nil : Integer(v) * 1024
      end

      def self.over_limit(handle, pid, limits)
        m = memory(pid)
        return nil unless m && m > limits.memory_bytes

        handle.memory = m
        "memory"
      end

      def self.death_cause(handle, _status) = handle.memory ? "memory" : "died"

      def self.kill(_handle) = nil

      def self.cleanup(_handle) = nil
    end
  end
end
