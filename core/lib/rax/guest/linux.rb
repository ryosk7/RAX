# frozen_string_literal: true

require "securerandom"
require "rax/guest/seccomp"

module Rax
  class Guest
    # The Linux launch (design 5.2): a systemd user scope bounds memory and tasks, bubblewrap builds an empty
    # mount namespace with the project read-only and scratch read-write at their real paths, and seccomp
    # denies the rest. The bwrap options travel through fd 9 and the filter through fd 10, so host paths do not
    # show in the guest's /proc/1/cmdline.
    module Linux
      BWRAP = "/usr/bin/bwrap"
      SYSTEMD_RUN = "/usr/bin/systemd-run"
      SYSTEMCTL = "/usr/bin/systemctl"
      ENV_BIN = "/usr/bin/env"
      GUEST_PREFIX = "/opt/ruby"
      GUEST_DRIVER_DIR = "/rax"
      ZONEINFO = "/usr/share/zoneinfo"
      CGROUP_ROOT = "/sys/fs/cgroup"

      Launch = Data.define(:argv, :env, :fds, :handle)

      # The scope's unit name, its cgroup directory once known, and the pid.
      class Handle
        attr_accessor :unit, :cgroup, :pid, :oom

        def initialize(unit) = @unit = unit
      end

      # Every requirement, checked before a launch. Raises ContainmentUnavailable naming what is missing.
      def self.check!
        missing = []
        missing << "x86_64 Linux (the seccomp filter uses x86_64 syscall numbers)" unless RUBY_PLATFORM.start_with?("x86_64-linux")
        executables.each { |path, what| missing << "#{what} at #{path}" unless File.executable?(path) }
        missing << "a systemd user instance (XDG_RUNTIME_DIR is unset)" unless ENV["XDG_RUNTIME_DIR"]
        controllers = user_controllers
        %w[memory pids].each do |c|
          missing << "cgroup delegation of the #{c} controller to the systemd user instance" unless controllers.include?(c)
        end
        max_ns = read("/proc/sys/user/max_user_namespaces").to_i
        missing << "unprivileged user namespaces (user.max_user_namespaces is 0)" if max_ns.zero?
        if read("/proc/sys/kernel/apparmor_restrict_unprivileged_userns").strip == "1"
          missing << "an AppArmor profile that lets bwrap create user namespaces " \
                     "(kernel.apparmor_restrict_unprivileged_userns is 1)"
        end
        return if missing.empty?

        raise ContainmentUnavailable, "the Linux guest needs: #{missing.join('; ')}"
      end

      def self.executables
        { BWRAP => "bubblewrap (apt install bubblewrap)", SYSTEMD_RUN => "systemd-run", SYSTEMCTL => "systemctl",
          ENV_BIN => "env" }
      end

      def self.read(path)
        File.read(path)
      rescue SystemCallError
        ""
      end

      def self.user_controllers
        uid = Process.uid
        dir = File.join(CGROUP_ROOT, "user.slice", "user-#{uid}.slice", "user@#{uid}.service")
        read(File.join(dir, "cgroup.controllers")).split
      end

      def self.launch(spec, driver_args)
        handle = Handle.new("rax-#{SecureRandom.hex(6)}")
        args_r, args_w = IO.pipe(binmode: true)
        args_w.write(bwrap_options(spec, 10).map { "#{_1}\0" }.join)
        args_w.close
        sc_r, sc_w = IO.pipe(binmode: true)
        sc_w.write(Seccomp.program)
        sc_w.close
        limits = spec.limits
        argv = [
          SYSTEMD_RUN, "--user", "--scope", "--quiet", "--unit", handle.unit,
          "-p", "MemoryMax=#{limits.memory_bytes}", "-p", "MemorySwapMax=0", "-p", "TasksMax=#{limits.tasks}", "--",
          ENV_BIN, "-i", BWRAP, "--args", "9", "--",
          guest_path(spec, spec.ruby.ruby), *driver_args.map { guest_path(spec, _1) }
        ]
        env = ENV.slice("XDG_RUNTIME_DIR", "DBUS_SESSION_BUS_ADDRESS").merge("PATH" => "/usr/bin:/bin")
        Launch.new(argv: argv, env: env, fds: { 9 => args_r, 10 => sc_r }, handle: handle)
      end

      # The Ruby install appears at /opt/ruby and the driver at /rax; the project and scratch keep their paths.
      def self.guest_path(spec, path)
        prefix = spec.ruby.prefix
        return GUEST_PREFIX + path.delete_prefix(prefix) if path == prefix || path.start_with?(prefix + "/")
        return File.join(GUEST_DRIVER_DIR, File.basename(path)) if path == DRIVER

        path
      end

      def self.bwrap_options(spec, seccomp_fd)
        a = %w[--unshare-all --unshare-user --disable-userns --die-with-parent --new-session --clearenv
               --cap-drop ALL --hostname sandbox --symlink usr/lib /lib --symlink usr/lib64 /lib64]
        shared_libs(spec.ruby).each { |src, dst| a += ["--ro-bind", src, dst] }
        a += ["--ro-bind", spec.ruby.prefix, GUEST_PREFIX, "--ro-bind", File.dirname(DRIVER), GUEST_DRIVER_DIR]
        a += ["--ro-bind", ZONEINFO, ZONEINFO] if File.directory?(ZONEINFO)
        a += ["--ro-bind", spec.iseq, spec.iseq] if spec.iseq
        a += ["--ro-bind", spec.project, spec.project, "--bind", spec.scratch, spec.scratch]
        a += ["--bind", spec.knowledge, spec.knowledge] if spec.knowledge
        a += ["--dev", "/dev", "--proc", "/proc"]
        guest_env(spec).each { |k, v| a += ["--setenv", k, v] }
        a += ["--chdir", spec.project, "--remount-ro", "/", "--remount-ro", "/dev", "--seccomp", seccomp_fd.to_s]
        a
      end

      def self.guest_env(spec)
        env = { "HOME" => spec.scratch, "TMPDIR" => spec.scratch, "PATH" => "/usr/bin:/bin", "LANG" => "C.UTF-8" }
        tz = ENV["TZ"] || host_zone
        env["TZ"] = tz if tz
        env
      end

      def self.host_zone
        target = File.readlink("/etc/localtime")
        target[%r{zoneinfo/(.+)\z}, 1]
      rescue SystemCallError
        nil
      end

      # Shared libraries outside the prefix that the Ruby binary and its extensions load, as [source realpath,
      # destination under the merged /usr], found with ldd.
      def self.shared_libs(ruby)
        @shared_libs ||= {}
        @shared_libs[ruby.prefix] ||= begin
          bins = [ruby.ruby] + Dir.glob(File.join(ruby.prefix, "**", "*.so"))
          paths = bins.flat_map do |b|
            IO.popen(["ldd", b], err: File::NULL, &:read).to_s.scan(%r{(/\S+) \(0x}).flatten
          end
          libs = paths.uniq.reject { _1.start_with?(ruby.prefix + "/") }.map do |p|
            [File.realpath(p), File.join(File.realpath(File.dirname(p)), File.basename(p))]
          end.uniq
          raise ContainmentUnavailable, "ldd found no libc for #{ruby.ruby}" if libs.none? { _1[1].include?("libc.so") }

          libs
        end
      end

      def self.started(handle, pid)
        handle.pid = pid
      end

      # The scope's cgroup, once systemd-run has moved the launched process into it.
      def self.cgroup(handle)
        return handle.cgroup if handle.cgroup

        rel = read("/proc/#{handle.pid}/cgroup")[/^0::(.*)$/, 1]
        handle.cgroup = File.join(CGROUP_ROOT, rel) if rel&.end_with?("/#{handle.unit}.scope")
      end

      # The guest checks itself (design 5.4): seccomp on, no new privileges, no capabilities, its own cgroup
      # namespace, the project and the outside not writable, scratch writable. The host checks the scope.
      def self.verify_boot(boot, handle, spec)
        c = boot["containment"]
        return ["no self-report"] unless c.is_a?(Hash)

        problems = []
        problems << "seccomp is #{c['Seccomp'].inspect}, not 2" unless c["Seccomp"] == "2"
        problems << "NoNewPrivs is #{c['NoNewPrivs'].inspect}" unless c["NoNewPrivs"] == "1"
        problems << "CapEff is #{c['CapEff'].inspect}" unless c["CapEff"] == "0000000000000000"
        problems << "the guest sees the host's cgroups" unless c["cgroup"] == "0::/"
        problems << "the project is writable" if c["write_project"] == "allowed"
        problems << "the outside of scratch is writable" if c["write_outside"] == "allowed"
        problems << "scratch is not writable (#{c['write_scratch']})" unless c["write_scratch"] == "allowed"
        if spec.knowledge && c["write_knowledge"] != "allowed"
          problems << ".rax is not writable (#{c['write_knowledge']})"
        end
        problems << "the guest runs Ruby #{boot['ruby'].inspect}" unless boot["ruby"] == spec.ruby.version
        dir = cgroup(handle)
        if dir.nil?
          problems << "the guest is not in its systemd scope"
        else
          max = read(File.join(dir, "memory.max")).strip
          problems << "the scope's memory.max is #{max}" unless max == spec.limits.memory_bytes.to_s
        end
        problems
      end

      # The kernel enforces memory and tasks; the host only watches for its OOM kills, so that it can say why
      # the guest died.
      def self.over_limit(handle, _pid, _limits)
        dir = cgroup(handle)
        return nil unless dir

        events = read(File.join(dir, "memory.events"))
        handle.oom = true if %w[oom oom_kill].any? { events[/^#{_1} (\d+)/, 1].to_i.positive? }
        handle.oom ? "memory" : nil
      end

      # The scope's cgroup may be gone by the time the host sees the guest exit; then the scope's Result says
      # whether it was the kernel's OOM kill.
      def self.death_cause(handle, _status)
        return "memory" if over_limit(handle, nil, nil)
        return "memory" if unit_result(handle) == "oom-kill"

        "died"
      end

      # systemd records an OOM kill in the scope's Result until the unit is reset.
      def self.unit_result(handle)
        out = IO.popen([SYSTEMCTL, "--user", "show", "-p", "Result", "--value", "#{handle.unit}.scope"], err: File::NULL, &:read)
        out.to_s.strip
      rescue SystemCallError
        ""
      end

      def self.kill(handle)
        dir = cgroup(handle)
        File.write(File.join(dir, "cgroup.kill"), "1") if dir && File.exist?(File.join(dir, "cgroup.kill"))
      rescue SystemCallError
        nil
      end

      # A scope that failed (an OOM kill) stays loaded until it is reset.
      def self.cleanup(handle)
        system(SYSTEMCTL, "--user", "reset-failed", "#{handle.unit}.scope", out: File::NULL, err: File::NULL)
      end
    end
  end
end
