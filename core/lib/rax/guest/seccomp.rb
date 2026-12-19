# frozen_string_literal: true

module Rax
  class Guest
    # The Linux guest's seccomp filter (design 5.2): the classic BPF denylist the Linux probe measured
    # (experiments/linux/RESULTS.md), x86_64 only. It denies 69 syscalls, fork and vfork, clone3 (ENOSYS, so
    # glibc falls back to clone, whose flags BPF can read), clone with a namespace flag or without
    # CLONE_THREAD (threads only), and the TIOCSTI and TIOCLINUX ioctls. Everything else is allowed: an
    # allowlist breaks arbitrary Ruby.
    module Seccomp
      # x86_64 syscall numbers (stable ABI; checked against asm/unistd_64.h of Linux 6.14 headers;
      # open_tree_attr is 6.15 and simply returns ENOSYS on older kernels).
      NR = {
        read: 0, write: 1, open: 2, close: 3, stat: 4, fstat: 5, lstat: 6, poll: 7, lseek: 8, mmap: 9, mprotect: 10,
        munmap: 11, brk: 12, rt_sigaction: 13, rt_sigprocmask: 14, rt_sigreturn: 15, ioctl: 16, pread64: 17,
        pwrite64: 18, readv: 19, writev: 20, access: 21, pipe: 22, select: 23, sched_yield: 24, mremap: 25,
        msync: 26, mincore: 27, madvise: 28, dup: 32, dup2: 33, nanosleep: 35, getitimer: 36, setitimer: 38,
        getpid: 39, sendfile: 40, socket: 41, connect: 42, sendto: 44, recvfrom: 45, sendmsg: 46, recvmsg: 47,
        shutdown: 48, bind: 49, listen: 50, getsockname: 51, getpeername: 52, socketpair: 53, setsockopt: 54,
        getsockopt: 55, clone: 56, fork: 57, vfork: 58, execve: 59, exit: 60, wait4: 61, kill: 62, uname: 63,
        fcntl: 72, flock: 73, fsync: 74, fdatasync: 75, truncate: 76, ftruncate: 77, getdents: 78, getcwd: 79,
        chdir: 80, fchdir: 81, rename: 82, mkdir: 83, rmdir: 84, creat: 85, link: 86, unlink: 87, symlink: 88,
        readlink: 89, chmod: 90, fchmod: 91, umask: 95, gettimeofday: 96, getrlimit: 97, getrusage: 98,
        sysinfo: 99, times: 100, ptrace: 101, getuid: 102, syslog: 103, getgid: 104, geteuid: 107, getegid: 108,
        setpgid: 109, getppid: 110, getpgrp: 111, setsid: 112, getgroups: 115, getpgid: 121, getsid: 124,
        capget: 125, rt_sigpending: 127, rt_sigtimedwait: 128, rt_sigsuspend: 130, sigaltstack: 131, utime: 132,
        uselib: 134, personality: 135, ustat: 136, statfs: 137, fstatfs: 138, sysfs: 139, getpriority: 140,
        sched_getparam: 143, sched_getscheduler: 145, mlock: 149, munlock: 150, vhangup: 153, pivot_root: 155,
        _sysctl: 156, prctl: 157, arch_prctl: 158, adjtimex: 159, setrlimit: 160, chroot: 161, sync: 162,
        acct: 163, settimeofday: 164, mount: 165, umount2: 166, swapon: 167, swapoff: 168, reboot: 169,
        sethostname: 170, setdomainname: 171, iopl: 172, ioperm: 173, create_module: 174, init_module: 175,
        delete_module: 176, get_kernel_syms: 177, query_module: 178, quotactl: 179, nfsservctl: 180, gettid: 186,
        readahead: 187, getxattr: 191, lgetxattr: 192, fgetxattr: 193, tkill: 200, time: 201, futex: 202,
        sched_setaffinity: 203, sched_getaffinity: 204, lookup_dcookie: 212, epoll_create: 213, getdents64: 217,
        set_tid_address: 218, restart_syscall: 219, fadvise64: 221, timer_create: 222, timer_settime: 223,
        timer_gettime: 224, timer_getoverrun: 225, timer_delete: 226, clock_settime: 227, clock_gettime: 228,
        clock_getres: 229, clock_nanosleep: 230, exit_group: 231, epoll_wait: 232, epoll_ctl: 233, tgkill: 234,
        utimes: 235, mbind: 237, set_mempolicy: 238, kexec_load: 246, waitid: 247, add_key: 248,
        request_key: 249, keyctl: 250, migrate_pages: 256, openat: 257, mkdirat: 258, newfstatat: 262,
        unlinkat: 263, renameat: 264, linkat: 265, symlinkat: 266, readlinkat: 267, fchmodat: 268,
        faccessat: 269, pselect6: 270, ppoll: 271, unshare: 272, set_robust_list: 273, get_robust_list: 274,
        move_pages: 279, utimensat: 280, epoll_pwait: 281, timerfd_create: 283, eventfd: 284, fallocate: 285,
        timerfd_settime: 286, timerfd_gettime: 287, accept4: 288, eventfd2: 290, epoll_create1: 291, dup3: 292,
        pipe2: 293, preadv: 295, pwritev: 296, perf_event_open: 298, recvmmsg: 299, fanotify_init: 300,
        prlimit64: 302, name_to_handle_at: 303, open_by_handle_at: 304, clock_adjtime: 305, syncfs: 306,
        sendmmsg: 307, setns: 308, getcpu: 309, process_vm_readv: 310, process_vm_writev: 311, kcmp: 312,
        finit_module: 313, renameat2: 316, getrandom: 318, memfd_create: 319, kexec_file_load: 320, bpf: 321,
        execveat: 322, userfaultfd: 323, membarrier: 324, mlock2: 325, copy_file_range: 326, preadv2: 327,
        pwritev2: 328, pkey_mprotect: 329, statx: 332, rseq: 334, io_uring_setup: 425, io_uring_enter: 426,
        io_uring_register: 427, open_tree: 428, move_mount: 429, fsopen: 430, fsconfig: 431, fsmount: 432,
        fspick: 433, pidfd_open: 434, clone3: 435, close_range: 436, openat2: 437, pidfd_getfd: 438,
        faccessat2: 439, mount_setattr: 442, quotactl_fd: 443, set_mempolicy_home_node: 450, statmount: 457,
        listmount: 458, open_tree_attr: 467
      }.freeze
    
      # Denied with EPERM. A superset of the earlier 42-syscall list (evidence E1).
      # Denied with EPERM. A superset of the earlier 42-syscall list (evidence E1).
      DENY = %i[
        ptrace process_vm_readv process_vm_writev kcmp pidfd_getfd
        mount umount2 pivot_root chroot open_tree move_mount fsopen fsconfig fsmount fspick mount_setattr
        open_tree_attr statmount listmount
        unshare setns
        kexec_load kexec_file_load init_module finit_module delete_module create_module get_kernel_syms query_module
        bpf perf_event_open userfaultfd io_uring_setup io_uring_enter io_uring_register
        keyctl add_key request_key
        open_by_handle_at name_to_handle_at fanotify_init lookup_dcookie
        personality acct syslog uselib ustat sysfs _sysctl vhangup nfsservctl quotactl quotactl_fd
        swapon swapoff reboot sethostname setdomainname iopl ioperm
        settimeofday clock_settime clock_adjtime adjtimex
        mbind set_mempolicy migrate_pages move_pages set_mempolicy_home_node
      ].freeze
      AUDIT_ARCH_X86_64 = 0xc000003e
      X32_SYSCALL_BIT = 0x40000000
      RET_KILL_PROCESS = 0x80000000
      RET_ERRNO = 0x00050000
      RET_ALLOW = 0x7fff0000
      EPERM = 1
      ENOSYS = 38
      CLONE_THREAD = 0x00010000
      CLONE_NS_FLAGS = 0x00020000 | 0x02000000 | 0x04000000 | 0x08000000 | 0x10000000 | 0x20000000 | 0x40000000
      TIOCSTI = 0x5412
      TIOCLINUX = 0x541c
      LD_W_ABS = 0x20
      JEQ_K = 0x15
      JSET_K = 0x45
      RET_K = 0x06
      OFF_NR = 0
      OFF_ARCH = 4
      OFF_ARG0_LO = 16
      OFF_ARG1_LO = 24

      # A tiny assembler: jump targets are labels, resolved to the 8-bit relative offsets of classic BPF.
      class Asm
        def initialize = @items = []
        def label(name) = @items << [:label, name]
        def ld(off) = @items << [LD_W_ABS, nil, nil, off]
        def ret(k) = @items << [RET_K, nil, nil, k]
        def jeq(k, jt, jf = nil) = @items << [JEQ_K, jt, jf, k]
        def jset(k, jt, jf = nil) = @items << [JSET_K, jt, jf, k]
    
        def assemble
          at = {}
          insns = []
          @items.each { |it| it[0] == :label ? at[it[1]] = insns.size : insns << it }
          insns.each_with_index.map do |(code, jt, jf, k), i|
            rel = ->(target) do
              next 0 if target.nil?
              d = at.fetch(target) - (i + 1)
              raise "BPF jump out of range: #{target} #{d}" unless (0..255).cover?(d)
              d
            end
            [code, rel.call(jt), rel.call(jf), k].pack("vCCV")
          end.join
        end
      end

      # The filter program, as the bytes bwrap reads from its --seccomp fd.
      def self.program
        a = Asm.new
        a.ld(OFF_ARCH)
        a.jeq(AUDIT_ARCH_X86_64, :arch_ok)
        a.ret(RET_KILL_PROCESS)
        a.label(:arch_ok)
        a.ld(OFF_NR)
        a.jset(X32_SYSCALL_BIT, :eperm)
        a.jeq(NR.fetch(:clone3), :enosys)
        a.jeq(NR.fetch(:clone), :clone)
        a.jeq(NR.fetch(:ioctl), :ioctl)
        DENY.each { a.jeq(NR.fetch(_1), :eperm) }
        %i[fork vfork].each { a.jeq(NR.fetch(_1), :eperm) }
        a.ret(RET_ALLOW)
        a.label(:clone)
        a.ld(OFF_ARG0_LO)
        a.jset(CLONE_NS_FLAGS, :eperm)
        a.jset(CLONE_THREAD, :allow, :eperm) # fork, vfork and posix_spawn all clone without CLONE_THREAD
        a.label(:ioctl)
        a.ld(OFF_ARG1_LO)
        a.jeq(TIOCSTI, :eperm)
        a.jeq(TIOCLINUX, :eperm)
        a.label(:allow)
        a.ret(RET_ALLOW)
        a.label(:eperm)
        a.ret(RET_ERRNO | EPERM)
        a.label(:enosys)
        a.ret(RET_ERRNO | ENOSYS)
        a.assemble
      end
    end
  end
end
