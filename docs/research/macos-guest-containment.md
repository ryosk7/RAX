# Containing the CRuby guest on macOS

Research for D-0011 (the LLM's Ruby runs on CRuby), D-0012 (RAX runs on macOS) and D-0013 (macOS is verified by
scripts run on the person's own Mac). Written on 2026-12-18 on a Linux machine. **Nothing in this file has been run on
macOS.** Every claim is labelled:

- **[docs: URL]**: stated by the linked source. Primary sources are Apple's man pages, Apple's open-source XNU kernel,
  and the Anthropic and OpenAI repositories. Secondary sources (blogs, forum threads) are named as such.
- **[measured]**: run by this research, on the Linux test host of `docs/design/evidence.md` (Ruby 4.0.7). No
  measurement here was taken on macOS.
- **[inference]**: reasoning, not checked. Each one is a candidate for the probe script in section 7.

Source revisions read: XNU `main` at `f6217f8` (2025-10-16, the xnu-12377 line, i.e. macOS 26), `openai/codex` `main`
at `f5a2ea1` (2026-12-18), `anthropic-experimental/sandbox-runtime` `main` at `49abe53` (2026-12-18).

## 0. Summary

- Seatbelt (`sandbox-exec` with a deny-default SBPL profile) is the only containment mechanism that runs the user's
  native macOS CRuby, starts in milliseconds, and needs nothing installed. Claude Code's sandbox (through
  `sandbox-runtime`) and Codex CLI both use it. Apple marks `sandbox-exec` deprecated, and its DTS says the profile
  language is undocumented and unsupported. It still ships and works.
- Published escapes of agent sandboxes in 2025-2026 were almost never a bug in Seatbelt itself. They came from
  permissive profiles (allow-default, Launch Services reachable, `file-mount` not denied) or from a trusted
  unsandboxed process later consuming something the sandboxed process wrote (git hooks, `.zshenv`, settings files,
  symlinks followed by the host). A deny-default profile with no Mach services, no exec beyond Ruby and no fork closes
  the first class by construction. The second class is a host design rule for RAX: treat the scratch directory as hostile.
- macOS has no cgroups. XNU source shows: `RLIMIT_CPU` sends `SIGXCPU` once, which the guest can catch, and there is
  no kill at the hard limit. `RLIMIT_NPROC` counts all of the user's processes. `RLIMIT_AS`/`RLIMIT_DATA` cap the
  total virtual map size, and whether that size is usable on Apple silicon is unknown. Per-process memory limits
  through jetsam need root or a private entitlement. So CPU, memory and disk need a host-side watchdog, fork needs
  Seatbelt (`process-fork` denied), and file size `RLIMIT_FSIZE` looks enforced.
- Recommendation: Seatbelt plus rlimits plus a host watchdog as the default on macOS, with the residual risks of
  section 6.3 stated to the person. VM-based isolation (Apple `container`, macOS 26+) can be an optional strong mode
  that reuses the Linux design inside the VM. Section 7 holds a probe script (unrun) whose output becomes the evidence D-0013 asks for.

## 1. What the guest needs, and what the Linux design gave

The Linux design (evidence E1, E2, E5, E7, E18) got its properties from these mechanisms, and macOS has none of them:

| Property | Linux mechanism (measured there) | macOS equivalent | Gap |
|---|---|---|---|
| Hidden host filesystem (ENOENT) | mount namespace, bind mounts (E1, E2) | Seatbelt path rules deny access, but paths still exist | the guest can probe for existence; host paths (e.g. `/Users/<name>/...` in the Ruby prefix) are visible as names [inference] |
| No network | network namespace (E2: ENETUNREACH) | Seatbelt `network*` denied | none expected [inference] |
| Syscall surface reduced | seccomp, 42 syscalls denied (E1) | none: Seatbelt mediates operations at MAC hooks, it does not filter syscalls | the whole XNU syscall and Mach trap surface stays reachable [inference] |
| No privilege tricks | user namespace, caps dropped, `NoNewPrivs` (E1) | setuid binaries cannot be exec'd because exec is limited to Ruby | depends on the exec rule |
| Memory cap | cgroup `memory.max`, kernel OOM kill (E5) | no cgroups; polling watchdog; maybe `RLIMIT_AS` | not a hard cap (section 4) |
| Process count | cgroup `pids.max`; `RLIMIT_NPROC` inside the userns (E5) | Seatbelt denies `process-fork` | `RLIMIT_NPROC` unusable (counts the whole UID, as E5 saw on the host) |
| CPU | `RLIMIT_CPU` -> SIGKILL at 2002.9 ms (E5) | `RLIMIT_CPU` -> catchable `SIGXCPU` | host watchdog needed |
| Disk | sized tmpfs, ENOSPC (E2) | none | host watchdog or a size-limited disk image |
| Kill everything | killing bwrap, pid-namespace init (E5) | `kill(-pgid)`; with fork denied there is only one process | none if fork is denied |
| Die with parent | `--die-with-parent` (with the E18 caveat) | no `PR_SET_PDEATHSIG`; EOF on the inherited pipe | a guest in a tight loop that ignores signals outlives a crashed host |
| Startup | 78 ms hardened (E7) | `sandbox-exec` compiles the profile at each launch | not measured; the probe script measures it |

## 2. Seatbelt

### 2.1 Status in current macOS

- `sandbox-exec(1)`: "The sandbox-exec command is DEPRECATED. Developers who wish to sandbox an app should instead
  adopt the App Sandbox feature." Options: `-f` file, `-n` named profile, `-p` profile string, `-D key=value`
  parameters. [docs: https://keith.github.io/xcode-man-pages/sandbox-exec.1.html (a mirror of the Xcode man page)]
- `sandbox_init(3)` is also marked deprecated. [docs: https://leancrew.com/all-this/man/man3/sandbox_init.html (mirror)]
- Apple DTS on the developer forums (secondary, but Apple staff): "the sandbox programming language (SBPL) has never
  been documented for third-party use, and thus is not considered API. That's why everything within `<sandbox.h>` is
  deprecated"; DTS treats it as an "implementation detail". It also notes that App Sandbox "relies on the same
  underlying sandbox implementation". [docs: https://developer.apple.com/forums/thread/777509]
- It is still used. Anthropic's `sandbox-runtime` runs commands under `/usr/bin/sandbox-exec -p <profile>` [docs:
  https://github.com/anthropic-experimental/sandbox-runtime/blob/49abe53d05cc28c6de5cf9d556aa397598608ffd/src/sandbox/macos-sandbox-utils.ts#L1709].
  Codex pins `/usr/bin/sandbox-exec` "only", so a tampered PATH cannot substitute it [docs:
  https://github.com/openai/codex/blob/f5a2ea15a858a37d3c31a9430cebd580b4164969/codex-rs/sandboxing/src/seatbelt.rs#L103-L107].
  Chromium calls `sandbox_init_with_parameters` directly, declaring it itself because it is not in the public header
  [docs: https://chromium.googlesource.com/chromium/src/+/HEAD/sandbox/mac/seatbelt_sandbox_design.md].
- A process already in a sandbox cannot enter a second one. `sandbox-runtime` notes that `sandbox-exec` then exits
  with 71 [docs: macos-sandbox-utils.ts#L1733-L1741 at the revision above]. If the coding agent ever started the RAX
  MCP server inside its own sandbox, the guest launch would fail with 71. RAX must detect that and refuse to run
  without containment, never fall back to an unsandboxed guest [inference].

### 2.2 The profile language (SBPL)

Scheme-like. A profile is `(version 1)`, a default decision, and rules `(allow|deny OPERATION FILTER...)`. When
several rules match, the later one wins [docs: comment in sandbox-runtime "Seatbelt is last-match-wins",
macos-sandbox-utils.ts#L454; the same comment notes a specific `deny file-write-unlink` is not overridden by a later
wildcard allow, #L956-L959]. There is no Apple reference. The sources are Chromium's design document, the
reverse-engineered "Apple Sandbox Guide" it cites, and the profiles in `/System/Library/Sandbox/Profiles` on any Mac
[docs: Chromium design doc above; https://arxiv.org/pdf/1608.04303 (SandBlaster, academic)].

Elements RAX needs, as used by the two agent profiles read for this research:

| Element | Meaning | Seen in |
|---|---|---|
| `(deny default)` | deny everything not allowed | Codex base, sandbox-runtime |
| `file-read*`, `file-write*`, `file-read-metadata`, `file-read-data`, `file-write-data`, `file-write-unlink`, `file-map-executable`, `file-ioctl` | file operation families; `*` is a prefix wildcard | both |
| `(subpath P)`, `(literal P)`, `(regex #"...")`, `(param "NAME")` with `-D NAME=value`, `(path-ancestors P)`, `(vnode-type DIRECTORY)`, `(require-all ...)`, `(require-not ...)` | filters | Codex (`param` for every writable root) |
| `network*`, `network-outbound (remote ip "localhost:PORT")`, `(remote unix-socket (subpath P))`, `system-socket (socket-domain AF_SYSTEM)` | network | both |
| `process-fork`, `process-exec`, `process-exec* ... (with no-sandbox)` | process creation; children inherit the sandbox | both |
| `process-info* (target same-sandbox)`, `signal (target same-sandbox)` | process introspection and signals | both |
| `mach-lookup (global-name "com.apple...")` | Mach/XPC service connections | both |
| `sysctl-read (sysctl-name ...)`, `(sysctl-name-prefix ...)` | sysctls | both |
| `iokit-open`, `ipc-posix-shm*`, `ipc-posix-sem`, `user-preference-read`, `lsopen`, `appleevent-send`, `file-mount`, `pseudo-tty`, `system-fcntl (fcntl-command N)` | other operations | both |

Paths are matched after symlink resolution. `/tmp`, `/var` and `/etc` are symlinks into `/private`, so rules must use
`/private/...` paths; both profiles allow metadata on the symlinks themselves [docs: Codex
`seatbelt_read_only_platform_defaults.sbpl`, "Allow resolution of standard system symlinks"]. `TMPDIR` on macOS is
under `/private/var/folders/...` [inference].

### 2.3 What CRuby needs to boot

From the two profiles and how dyld and CRuby work. All [inference] until the `boot` probe passes:

- **exec of the Ruby binary itself.** `sandbox-exec` enters the sandbox and then execs the command, so the profile
  must allow `process-exec` of exactly the real Ruby binary. A version-manager shim (a shell script) would also need
  `/bin/sh`, so RAX must resolve to the real Mach-O binary.
- **dyld and system libraries.** `file-read*` and `file-map-executable` on `/usr/lib`, `/System/Library/Frameworks`,
  `/System/Library/PrivateFrameworks` (CRuby on Darwin links CoreFoundation), and the `/Library/Apple/...`
  equivalents. Codex's platform defaults list these [docs:
  https://github.com/openai/codex/blob/f5a2ea15a858a37d3c31a9430cebd580b4164969/codex-rs/sandboxing/src/seatbelt_read_only_platform_defaults.sbpl].
  The dyld shared cache is normally already mapped in the shared region, so its file under
  `/System/Volumes/Preboot/Cryptexes/OS` may not be opened. The candidate profile allows it anyway.
- **The Ruby prefix.** `file-read*` and `file-map-executable` on the prefix (`libruby`, `lib/ruby/4.0.0`, extension
  `.bundle`s), plus the directories of non-system dylibs it links (Homebrew `openssl@3`, `libyaml`, `gmp` for a
  Homebrew or ruby-build Ruby). The probe script finds them with `otool -L`.
- **Devices.** `/dev/null` (read and write), `/dev/urandom` and `/dev/random` (read). CRuby's random seeding on Darwin
  goes through library calls (`getentropy`/CommonCrypto) rather than the device files, so these may be unneeded.
- **sysctls** that libSystem and Ruby read at start: `hw.ncpu`, `hw.activecpu`, `hw.pagesize`, `hw.optional.*`,
  `kern.osrelease`, `kern.osversion`, `kern.argmax` and the like. Both agent profiles allow a list of about 40;
  the candidate keeps the hardware and OS-version ones and drops `kern.hostname`, `kern.proc.*`,
  `net.routetable.*` and `vm.loadavg`.
- **Mach services: none intended.** `getpwuid` (used by `Dir.home` without `HOME`, and by `Etc`) needs
  `com.apple.system.opendirectoryd.libinfo`. DNS needs mDNSResponder. Logging needs `logd`. Setting `HOME`, `TZ=UTC`
  and `LANG=C` should keep boot free of them. If the probe's `boot` fails, the `log show` command it prints lists the
  denied operations.
- **`--disable-gems`**, as in E1, keeps RubyGems from scanning gem directories at boot. [measured: on Linux, `ruby
  --disable-gems -e 'RbConfig'` raises `NameError`; `-rrbconfig` is needed. The probe script hit this.]

### 2.4 How `sandbox-runtime` builds its profile

File: [docs: https://github.com/anthropic-experimental/sandbox-runtime/blob/49abe53d05cc28c6de5cf9d556aa397598608ffd/src/sandbox/macos-sandbox-utils.ts#L1077-L1296]
(`generateSandboxProfile`).

- Default `(deny default (with message "<logtag>"))`. An opt-in `allowByDefault` mode is `(allow default)` plus a
  deny of `appleevent-send file-mount job-creation lsopen mach-lookup mach-priv-task-port mach-task-name network*
  process-info-setcontrol signal system-socket` and of `/dev/bpf` ioctls.
- Always: `(allow process-exec)`, `(allow process-fork)`, `process-info*`/`signal`/`mach-priv-task-port` for
  `(target same-sandbox)`, `(allow user-preference-read)`, `(allow ipc-posix-shm)`, `(allow ipc-posix-sem)`,
  `(allow iokit-get-properties)`, IOKit open of `IOSurfaceRootUserClient` and `RootDomainUserClient`,
  `(allow distributed-notification-post)`, `system-socket` for `AF_SYSTEM` protocol 2.
- Mach services always allowed: `com.apple.audio.systemsoundserver`, `com.apple.distributed_notifications@Uv3`,
  `com.apple.FontObjectsServer`, `com.apple.fonts`, `com.apple.logd`, `com.apple.lsd.mapdb`,
  `com.apple.PowerManagement.control`, `com.apple.system.logger`, `com.apple.system.notification_center`,
  `com.apple.system.opendirectoryd.libinfo`, `...membership`, `com.apple.bsd.dirhelper`, `com.apple.securityd.xpc`,
  `com.apple.coreservices.launchservicesd`, `com.apple.SecurityServer`. Opt-in `allowAppleEvents` adds
  `appleevent-send`, `lsopen`, `com.apple.coreservices.appleevents`, `com.apple.CoreServices.coreservicesd` and
  the quarantine resolver ("needed for open/osascript to talk to other apps"). Opt-in `allowMachLookup` adds names.
- Network: without restriction `(allow network*)`. With restriction only the local proxy ports
  (`network-outbound (remote ip "localhost:PORT")`), and optionally Unix sockets by path. Domain filtering happens in
  the proxy, outside the sandbox.
- **File reads are allow-by-default**: `(allow file-read*)`, then denies for configured paths, then re-allows
  [docs: same file, #L903-L916]. Writes are deny-by-default with allowed roots, plus mandatory denies of "dangerous
  files" and directories under the working directory, `.git/hooks` and (by default) `.git/config` (#L107-L141).

### 2.5 How Codex CLI builds its profile

Files (all under `codex-rs/sandboxing/src/` at `f5a2ea1`):
[`seatbelt_base_policy.sbpl`](https://github.com/openai/codex/blob/f5a2ea15a858a37d3c31a9430cebd580b4164969/codex-rs/sandboxing/src/seatbelt_base_policy.sbpl),
[`seatbelt_network_policy.sbpl`](https://github.com/openai/codex/blob/f5a2ea15a858a37d3c31a9430cebd580b4164969/codex-rs/sandboxing/src/seatbelt_network_policy.sbpl),
[`seatbelt_read_only_platform_defaults.sbpl`](https://github.com/openai/codex/blob/f5a2ea15a858a37d3c31a9430cebd580b4164969/codex-rs/sandboxing/src/seatbelt_read_only_platform_defaults.sbpl),
[`seatbelt.rs`](https://github.com/openai/codex/blob/f5a2ea15a858a37d3c31a9430cebd580b4164969/codex-rs/sandboxing/src/seatbelt.rs).

- Base policy, "inspired by Chrome's sandbox policy": `(deny default)`; `(allow process-exec)` and
  `(allow process-fork)` with the comment "child processes inherit the policy of their parent"; `signal` and
  `process-info*` for `same-sandbox`; write of `/dev/null` only as a character device; a `sysctl-read` list of about 45
  names (hardware, `kern.os*`, `kern.hostname`, `kern.proc.pid.`/`kern.proc.pgrp.` prefixes, `net.routetable.`);
  `sysctl-write` of `kern.grade_cputype` ("misclassified as a write"); IOKit `RootDomainUserClient`; Mach
  `com.apple.system.opendirectoryd.libinfo` and `com.apple.PowerManagement.control`; `ipc-posix-sem`; a narrow
  `ipc-posix-shm` regex for OpenMP; `pseudo-tty` and `/dev/ttys*` with the `com.apple.sandbox.pty` extension.
- Filesystem rules are generated: each readable or writable root becomes `(subpath (param "WRITABLE_ROOT_n"))`
  with `-DWRITABLE_ROOT_n=<path>`, and read-only carve-outs inside writable roots use `(require-not (subpath (param
  ...)))` (seatbelt.rs#L415-L466, #L1000-L1009). Full-disk read is `(allow file-read*)`, the default for its
  read-only mode. Restricted read adds the platform-defaults file (system paths, `/usr/lib`, frameworks, `/dev/null`,
  `/dev/urandom`, `/private/etc`, about 20 Mach services for logging, trust, notifications and audio).
- Network enabled adds `AF_SYSTEM` sockets and Mach services for DNS configuration, TLS trust and `networkd`.
- Two explicit denies: `(deny system-fcntl (fcntl-command 80 110))`, because `F_MAKECOMPRESSED` and
  `F_TRANSFEREXTENTS` "mutate files through read-only descriptors, bypassing file-write* and file-ioctl. Even
  deny-default needs this explicit deny"; and `TIOCSTI` ioctls when a terminal is inherited (seatbelt.rs#L984-L996).
  The candidate profile copies the fcntl deny.

What this means for RAX: both agent profiles are built to let arbitrary developer tools work. They allow fork and
exec of anything, read the whole disk by default, and allow a dozen or more Mach services. RAX's guest only has to
run one known program, so its profile can be much narrower than either.

## 3. Known escapes and weaknesses (2025-2026)

GitHub security advisories (primary, from the vendors' own advisory pages, read through `gh api`):

| Advisory | Product | Class | Relevance to RAX |
|---|---|---|---|
| [GHSA-9gqj-5w7c-vx47](https://github.com/anthropic-experimental/sandbox-runtime/security/advisories/GHSA-9gqj-5w7c-vx47) (CVE-2025-66479, 2025-12) | sandbox-runtime | network not restricted when no allowed domains were configured (a profile-generation bug) | generate the profile from a fixed template; test that network is denied |
| [GHSA-w5fx-fh39-j5rw](https://github.com/openai/codex/security/advisories/GHSA-w5fx-fh39-j5rw) (CVE-2025-59532, 2025-09) | Codex CLI | a model-generated `cwd` became the writable root | the scratch path comes from the host only, never from guest or model input |
| [GHSA-7835-87q9-rgvv](https://github.com/anthropics/claude-code/security/advisories/GHSA-7835-87q9-rgvv) (CVE-2026-55607, 2026-06) | Claude Code | git worktree and symlink confusion plus fsmonitor overwrote `~/.zshenv`, which ran outside Seatbelt | sandboxed writes consumed by unsandboxed tools |
| [GHSA-vp62-r36r-9xqp](https://github.com/anthropics/claude-code/security/advisories/GHSA-vp62-r36r-9xqp) (CVE-2026-39861, 2026-04) | Claude Code | the sandbox created a symlink out of the workspace and the unsandboxed app wrote through it | **the RAX host must never follow links in scratch** |
| [GHSA-ff64-7w26-62rf](https://github.com/anthropics/claude-code/security/advisories/GHSA-ff64-7w26-62rf) (CVE-2026-25725, 2026-02) | Claude Code (bubblewrap) | a missing `settings.json` could be created and injected hooks ran on restart | scratch must not be a place any tool reads configuration from |
| [GHSA-8pcm-8jpx-hv8r](https://github.com/cursor/cursor/security/advisories/GHSA-8pcm-8jpx-hv8r) (CVE-2026-26268) | Cursor | writable `.git` config and hooks | same |
| [GHSA-3v8f-48vw-3mjx](https://github.com/cursor/cursor/security/advisories/GHSA-3v8f-48vw-3mjx) (CVE-2026-50549) | Cursor | an in-workspace symlink plus failed canonicalization led to an unsandboxed write | same as GHSA-vp62 |
| [GHSA-p9g2-cr55-cw9c](https://github.com/cursor/cursor/security/advisories/GHSA-p9g2-cr55-cw9c) (CVE-2026-73217) | Cursor (macOS) | a venv Python replaced inside the sandbox was later run outside by an extension | never execute anything from scratch on the host |
| [GHSA-v4xv-rqh3-w9mc](https://github.com/cursor/cursor/security/advisories/GHSA-v4xv-rqh3-w9mc) (CVE-2026-73218) | Cursor (macOS) | the agent launched a privileged Docker Desktop container and mounted the host home through `virtiofs0` | the Docker socket must be unreachable (Unix socket connect denied) |
| [GHSA-v234-4jrq-mgg6](https://github.com/anthropics/claude-code/security/advisories/GHSA-v234-4jrq-mgg6) (2026-09) | Claude Desktop (macOS) | a file type macOS executes on open, written by a sandboxed agent, ran when opened | the host and person must not open scratch output with LaunchServices |

Blog posts (secondary):

- Pillar Security, "Escaping Antigravity's allow-default Seatbelt" (2026-07-20). The profile was `(allow default)`
  with `launchservicesd` reachable and `file-mount` not denied. The researchers mounted `devfs` in `/tmp` to avoid the
  `com.apple.provenance` xattr, built an `.app` whose `Info.plist` set `BASH_ENV` through `LSEnvironment`, and opened
  it through Launch Services, so `launchd` started bash **outside** the sandbox. Their lesson: start from
  `(deny default)` [docs: https://www.pillar.security/blog/escaping-antigravitys-allow-default-seatbelt (blog)].
  Anything launchd starts on the sandboxed process's behalf (LaunchServices `open`, AppleScript/Apple Events to
  other apps, XPC services) runs with that service's privileges, not the sandbox's. Mach service reachability **is**
  the sandbox boundary on macOS [inference from the above and the opt-in comments in sandbox-runtime].
- Secondary aggregators also mention further 2026 Codex and Claude Code escapes ("Overpatch", "Heapjack",
  "Beltdown"). They were not confirmed against vendor advisories in this research and are not relied on.

Weakness classes, with the candidate profile's position on each:

| Vector | How it escapes | Candidate profile |
|---|---|---|
| `open(1)` / LaunchServices | launchd spawns the app unsandboxed | exec of `/usr/bin/open` denied; `lsopen` and all `mach-lookup` denied [inference: holds if no Mach service is allowed] |
| `osascript` / Apple Events | other apps act on the guest's behalf (e.g. Terminal `do script`) | exec denied; `appleevent-send` denied |
| Pasteboard | `pbpaste`/`pbcopy`, or the pasteboard Mach service | exec denied; `com.apple.pasteboard.1` not allowed |
| Child process inheritance | children inherit the sandbox; risk is only *unsandboxed* spawners (launchd, XPC) | fork denied anyway |
| `file-mount` (CVE-2023-32364 class, devfs) | build unprovenanced bundles | denied by default |
| fcntl `F_MAKECOMPRESSED`/`F_TRANSFEREXTENTS` | write through a read-only fd | explicitly denied, copied from Codex |
| Hard link of an outside file into scratch | read checks the link's path, which is in scratch [inference] | **unknown**; probed (`read via hard link`). If it is readable, scratch must live on its own volume |
| Unix sockets (Docker, ssh-agent, 1Password agent) | lateral movement | `network*` and `system-socket` denied |
| Host consumes scratch | symlinks, hard links, FIFOs, config files, executables | host rule (section 6.2) |
| `sandbox-exec` deprecation or behaviour change | profile silently weaker or startup broken after an OS update | the probe suite as a startup self-test and a check per OS update |
| XNU kernel or reachable-daemon bugs | shared kernel, no syscall filter | residual (section 6.3) |

## 4. Resource limits without cgroups

### 4.1 setrlimit on XNU

Read from XNU source; behaviour on a real Mac is [inference] until probed.

| Resource | XNU behaviour | Source | Usable for RAX |
|---|---|---|---|
| `RLIMIT_CPU` | at the soft limit the kernel sends `SIGXCPU` once and clears the timer; there is no `SIGKILL` at the hard limit (Linux sends one) | [docs: https://github.com/apple-oss-distributions/xnu/blob/f6217f891ac0bb64f3d375211650a4c1ff8ca1ea/bsd/kern/kern_sig.c#L3398-L3415], kern_resource.c#L1469-L1501 | only as a first signal; the guest can `trap("XCPU")`, so the host must enforce CPU |
| `RLIMIT_FSIZE` | checked in the vnode write path | [docs: .../bsd/vfs/vfs_vnops.c#L1265] | yes (SIGXFSZ, or EFBIG if ignored) [inference] |
| `RLIMIT_NOFILE` | capped at `min(RLIMIT_NOFILE, kern.maxfilesperproc)` | kern_resource.c#L1640-L1645 | yes |
| `RLIMIT_NPROC` | fork fails when the **real UID's total** process count exceeds the limit | [docs: .../bsd/kern/kern_fork.c#L269-L272] | no: same problem E5 measured on the Linux host; use Seatbelt `process-fork` instead |
| `RLIMIT_AS` | `setrlimit` calls `vm_map_set_size_limit`, EINVAL if current map size is already larger; `vm_map_enter` fails with `KERN_NO_SPACE` when the map size would exceed it; exec re-applies it to the new map | [docs: .../bsd/kern/kern_resource.c#L1647-L1654], [.../osfmk/vm/vm_map.c#L3676-L3722], [.../bsd/kern/kern_exec.c#L1531-L1532] | **unknown**: it caps total virtual size, and Apple-silicon processes reserve large address ranges, so a useful cap may stop Ruby from booting. Probed as INFO |
| `RLIMIT_DATA` | in current XNU the same check against total map size (not a data segment) | kern_resource.c#L1503-L1519, vm_map.c as above | same as `RLIMIT_AS` |
| `RLIMIT_RSS` | `#define RLIMIT_RSS RLIMIT_AS /* source compatibility alias */` | [docs: .../bsd/sys/resource.h#L509-L511] | not a resident-set limit |

Community reports disagree about whether `RLIMIT_AS`/`RLIMIT_DATA` work on macOS: some say they are "accepted but not
applied", others that `setrlimit` returns EINVAL [docs: https://issues.fast-downward.org/issue825 (tracker, old
macOS); several GitHub issues (secondary)]. The XNU code above explains both results (EINVAL below the current size;
enforced at `vm_map_enter`), but not whether a value that lets CRuby boot is low enough to matter.

### 4.2 Bounding memory

- **Jetsam / memorystatus.** `memorystatus_control` (including `MEMORYSTATUS_CMD_SET_JETSAM_TASK_LIMIT`) returns
  EPERM unless the caller is root or holds the private memorystatus entitlement [docs:
  .../bsd/kern/kern_memorystatus.c, `memorystatus_control`, "Need to be root or have entitlement"]. The private
  `posix_spawnattr_setjetsam_ext` attributes are applied in `exec` with no privilege check visible at that point
  [docs: .../bsd/kern/kern_exec.c#L4644-L4680]. But the function is private SPI (not in the public SDK headers), and
  whether a fatal limit set this way kills an unprivileged macOS process was not checked. Not recommended without a
  probe [inference].
- **Polling.** The host samples the guest's `phys_footprint` with `proc_pid_rusage(pid, RUSAGE_INFO_V2, ...)` (public
  `libproc.h`) and sends SIGKILL above the limit. On macOS, RSS undercounts because compressed pages are not resident.
  `phys_footprint` is the figure jetsam and Activity Monitor use [inference]. `task_info` on another process needs
  its task port, which is not available unprivileged [inference], so `proc_pid_rusage` is the practical call. A
  polling cap is not a hard cap. At 50 ms polling the Linux self-test overshot a 512 MiB limit by 1-10 MiB with 32 MiB
  allocations [measured, Linux, `ps rss`], but a guest can allocate faster than any poll. Past the cap macOS
  compresses and swaps instead of OOM-killing, so the cost of an overshoot is host slowdown, not a crash [inference].
- **Combination.** Use `RLIMIT_AS`/`RLIMIT_DATA` as the hard backstop if the probe shows a value exists that boots Ruby
  and stops a runaway allocation; poll `phys_footprint` for the real limit.

### 4.3 Fork bombs, process groups, CPU, wall time, disk, parent death

- **Fork.** Deny `process-fork` in the profile, so the guest is exactly one process. Whether `posix_spawn` and `vfork`
  are also stopped by the `process-fork` denial is not documented [inference]; the probe tests `fork`, `spawn` of
  `/bin/sh` and `spawn` of Ruby itself.
- **Kill.** Spawn with `pgroup: true`; kill with `Process.kill(:KILL, -pgid)` and also the pid. With fork denied, a
  `setsid`/`setpgid` escape from the group has no children to use [inference].
- **CPU.** Set `RLIMIT_CPU` (cheap first line), and have the host poll CPU time
  (`proc_pid_rusage` `ri_user_time + ri_system_time`, in Mach absolute-time units; or `ps -o time=`) and SIGKILL.
- **Wall time.** A host timer per turn, as on Linux (E5).
- **Disk.** `RLIMIT_FSIZE` bounds one file. Total scratch use needs polling (Linux self-test: a 128 MiB poll limit
  stopped the writer at 180 MiB [measured, Linux]). A hard bound is a size-limited APFS disk image or RAM disk
  (`hdiutil attach -nomount ram://...` + `diskutil erasevolume`) as scratch, which also makes hard links from
  user files into scratch impossible (different volume) [inference; not tested whether this works without admin rights].
- **Parent death.** macOS has no `PR_SET_PDEATHSIG`. If the host dies, the guest's read on its fd 3 pipe returns EOF
  and the driver exits. A guest stuck in a loop that ignores `SIGXCPU` keeps running. Mitigations: a driver thread
  that exits when `Process.ppid` changes (in-process, so LLM code can defeat it), and the host killing any guest pid
  recorded in its state directory at startup [inference].

## 5. Alternatives

| Option | Runs native macOS CRuby | Startup | Setup for a plugin user | Containment | Verdict |
|---|---|---|---|---|---|
| **Seatbelt (`sandbox-exec`)** | yes | ms; profile compiled per launch [inference]; measured by the probe | none | MAC policy on a shared kernel; deny-default; deprecated and undocumented | **default** |
| **Apple Containerization / `container` CLI** | no: Linux CRuby in a per-container lightweight VM | "sub-second" for a container [docs: https://github.com/apple/containerization]; a VM boot per guest, amortised because the guest persists across turns | macOS 26+ and Apple silicon only; signed `.pkg` with an admin password; `container system start` [docs: https://github.com/apple/container] | hypervisor boundary, and the Linux design (bwrap, seccomp, cgroups: E1, E2, E5) can run unchanged inside the VM | **optional strong mode** |
| Virtualization.framework directly | no (Linux guest) or a macOS VM (GBs, slow) | seconds [inference] | RAX would ship a kernel and rootfs and need the `com.apple.security.virtualization` entitlement, i.e. a signed helper app [inference] | hypervisor | too much to build; `container` already wraps it |
| Lima / Colima | no (Linux VM) | VM boot tens of seconds, then `exec` into it fast [inference] | Homebrew install, a running VM, GBs of disk | hypervisor; Lima mounts the home directory by default (read-only in recent versions) [inference] | only if the person already runs it |
| Docker Desktop | no (Linux VM) | daemon running; container start sub-second [inference] | install, licence terms for larger companies, daemon | hypervisor, but the Docker socket is itself an escape path (GHSA-v4xv) | no |
| App Sandbox entitlements | yes, but the Ruby binary would have to be re-signed with `com.apple.security.app-sandbox` | ms [inference] | codesigning a copy of Ruby and its bundles; a container directory under `~/Library/Containers` | the same kernel mechanism as Seatbelt with Apple's fixed, supported policy; no per-path read rule for the Ruby prefix outside the container except through entitlement exceptions [inference] | not a fit: coarse, and signing burden |
| Endpoint Security | n/a (monitoring and authorization API, not a sandbox) | - | Apple-granted entitlement, system extension, user approval in System Settings, Full Disk Access | system-wide authorization of exec/open events | no: unavailable to a plugin |

## 6. Recommendation

### 6.1 Launch

1. Resolve the guest Ruby to its real Mach-O binary and prefix (`File.realpath`), and refuse shims.
2. Create `work` (driver, read-only for the guest) and `scratch` (read-write) as fresh directories in a RAX state
   directory, never inside the user's project or home configuration paths. Use their realpaths (`/private/...`).
3. Spawn `/usr/bin/sandbox-exec -p <profile> -D RUBY_BIN=... -D RUBY_PREFIX=... -D WORK_DIR=... -D SCRATCH_DIR=...
   <ruby> --disable-gems <driver>` with: `unsetenv_others: true` and a fixed environment (`HOME=scratch`,
   `TMPDIR=scratch`, `PATH=/usr/bin:/bin`, `LANG=C`, `TZ=UTC`), `in: File::NULL` (E18: never inherit the host's stdin),
   fds 3/4 as the only extra fds, `pgroup: true`, `chdir: scratch`, rlimits `CPU`, `FSIZE`, `NOFILE 64`, `CORE 0`, and
   `AS`/`DATA` only if the probe shows a useful value.
4. Host watchdog thread: `phys_footprint`, CPU time and scratch size every 50 ms; wall clock per turn; SIGKILL to the
   group on breach; then the existing abort-and-replay recovery (E5).
5. If `sandbox-exec` exits 71, or the `boot` self-check fails, refuse to run the guest and report it. Never run it
   unsandboxed.

Candidate profile: the `PROFILE_TEMPLATE` in the script in section 7, reproduced here. The script adds two generated
rules: `file-read-metadata` on the ancestors of each allowed root, and read and map rules for dylib directories
outside the prefix.

```scheme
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

; Devices.
(allow file-read* file-write-data (literal "/dev/null"))
(allow file-read* (literal "/dev/urandom") (literal "/dev/random"))

; The guest's own directories.
(allow file-read* (subpath (param "WORK_DIR")))
(allow file-read* file-write* (subpath (param "SCRATCH_DIR")))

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

; Not allowed (by deny default): network*, system-socket, mach-lookup (no services at all),
; lsopen, appleevent-send, file-mount, ipc-posix-*, iokit-*, user-preference-*,
; pseudo-tty, file-ioctl, sysctl-write, process-fork, mach-priv-task-port.

; fcntls that change files through read-only descriptors (from Codex's profile).
(deny system-fcntl (fcntl-command 80 110))
```

### 6.2 Host rules that the advisories imply

- The host never follows symlinks or hard links found in scratch, never opens FIFOs or devices there, reads only
  regular files with a size bound (`lstat`, `O_NOFOLLOW`), never executes, `require`s or `dlopen`s anything from
  scratch, and never hands scratch files to `open(1)`/LaunchServices.
- The scratch path is chosen by the host only (GHSA-w5fx).
- Scratch is not the project directory and contains nothing another tool treats as configuration (`.git`, shell rc,
  agent settings).

### 6.3 Residual risks, stated plainly

1. **Unsupported mechanism.** SBPL is undocumented and `sandbox-exec` deprecated. An OS update can change behaviour or
   remove it. Then RAX on macOS stops working (a fail-closed outcome if the self-check gates launch) or, worse,
   silently allows more. Mitigation: run the probe suite after each macOS update, and run the cheap probes at RAX start.
2. **Shared kernel, no syscall filter.** Unlike Linux seccomp (E1), every XNU syscall and Mach trap is reachable.
   A kernel bug, or a bug in any service the profile allows, is an escape with the person's full user privileges:
   same UID, no user namespace. The profile allows no Mach services, which shrinks the daemon surface to almost nothing.
   The kernel surface stays.
3. **Native code is reachable.** `fiddle` is a bundled gem in Ruby 4.0. Its files are under the readable prefix, so
   LLM code can add it to `$LOAD_PATH` and call any libSystem function [inference]. The boundary must hold against
   arbitrary native code. Seatbelt is enforced in the kernel, so this does not bypass it, but it voids any reliance on
   "Ruby has no API for X".
4. **Memory is not hard-capped** unless `RLIMIT_AS`/`RLIMIT_DATA` prove usable. The poll can overshoot by however much
   the guest allocates between samples. The consequence is host memory pressure and swap, not a host crash [inference].
5. **CPU** is bounded by the host watchdog, not the kernel (`SIGXCPU` is catchable). **Disk** is bounded by polling
   unless scratch is a sized disk image.
6. **Information disclosure** within the allowed set: the Ruby prefix path (which includes the user name if Ruby lives
   under `/Users/<name>`), OS version and hardware sysctls, and the existence of paths, which the guest may tell
   apart from absent ones by error code. Linux hid all of this (E2); macOS cannot.
7. **Hard links** of user files into scratch may make them readable. Unknown until probed. The fix is a separate
   volume for scratch.
8. **Orphaned guest** if the host is killed while the guest ignores signals in a loop.
9. **Everything above is unverified on macOS.** The design must not cite any of it as evidence until the person's
   Mac has produced the probe output (D-0013).

## 7. Probe script (UNRUN on macOS)

Status: **unrun on macOS.** On the Linux host it was syntax-checked and run in its unsandboxed self-test mode
(`RAX_PROBE_NO_SANDBOX=1`), which exercises the harness only. Every containment probe reported FAIL there, as it
should without a sandbox; the boot, controls, NOFILE, FSIZE, CPU-rlimit, CPU-watchdog, memory-watchdog, wall-clock
and disk-watchdog probes reported PASS [measured, Linux, Ruby 4.0.7]. That shows the probes detect a missing sandbox
and the watchdogs fire. It says nothing about Seatbelt.

How to run on the Mac:

```sh
export RAX_RUBY=/path/to/ruby-4.0/bin/ruby   # the real binary, not a shim
"$RAX_RUBY" rax-macos-probe.rb | tee probe-$(sw_vers -productVersion).txt
# if "boot" fails, the denials are in:
log show --last 2m --style compact --predicate 'sender == "Sandbox"' | grep -i deny
# to see the exact generated profile:
RAX_PROBE_PRINT_PROFILE=1 "$RAX_RUBY" rax-macos-probe.rb
```

It creates three temporary directories and removes them at exit. One probe tries to create `~/rax-probe-<random>`
from inside the guest; if that succeeds, the host deletes the file and reports FAIL. If the sandbox were broken, the
`spawn open` probe would open Calculator. Expected under a working profile: every line PASS, except the INFO lines,
which are measurements to copy into the evidence file (`RLIMIT_AS`/`RLIMIT_DATA` behaviour, `XCPU` trapped, spawn
latency).

```ruby
# frozen_string_literal: true
#
# rax-macos-probe.rb - UNRUN on macOS. Launches a CRuby guest under a candidate
# Seatbelt profile and probes containment and resource limits.
#
# Usage on the Mac (any Ruby >= 3.3 can run this host script; the guest is RAX_RUBY):
#   RAX_RUBY=/path/to/ruby-4.0/bin/ruby "$RAX_RUBY" rax-macos-probe.rb
# Optional:
#   RAX_EXTRA_READ=/dir1:/dir2   extra directories the guest may read and map (dylib deps)
#   RAX_PROBE_PRINT_PROFILE=1    print the generated profile and exit
#   RAX_PROBE_NO_SANDBOX=1       run without sandbox-exec (harness self-test; most probes must FAIL)
#
# Output: one line per probe: PASS | FAIL | SKIP | INFO, name, detail.
# Nothing is written outside fresh temporary directories, except one probe that
# tries to create ~/rax-probe-<random> from inside the guest; the host deletes it
# if it appears (and reports FAIL).

require "socket"
require "tmpdir"
require "fileutils"
require "securerandom"

NO_SANDBOX = ENV["RAX_PROBE_NO_SANDBOX"] == "1"
SANDBOX_EXEC = "/usr/bin/sandbox-exec"
MiB = 1024 * 1024

def line(kind, name, detail = "")
  puts format("%-4s %-28s %s", kind, name, detail)
  $stdout.flush
end

def abort_with(msg)
  warn "rax-macos-probe: #{msg}"
  exit 2
end

# ---------------------------------------------------------------- setup

ruby_env = ENV["RAX_RUBY"] or abort_with("set RAX_RUBY to the guest CRuby binary")
RUBY_BIN = File.realpath(ruby_env)
magic = File.binread(RUBY_BIN, 4).unpack1("N")
macho = [0xcffaedfe, 0xcefaedfe, 0xcafebabe, 0xfeedfacf].include?(magic)
elf = magic == 0x7f454c46
abort_with("#{RUBY_BIN} is not a Mach-O binary (a shim script?); point RAX_RUBY at the real ruby") unless macho || (NO_SANDBOX && elf)
abort_with("#{SANDBOX_EXEC} not found") unless NO_SANDBOX || File.executable?(SANDBOX_EXEC)

info = IO.popen([RUBY_BIN, "--disable-gems", "-rrbconfig", "-e",
                 'print RUBY_VERSION, "\n", RbConfig::CONFIG["prefix"], "\n", RbConfig::CONFIG["libdir"]'], &:read)
GUEST_VERSION, prefix_raw, _libdir = info.split("\n")
RUBY_PREFIX = File.realpath(prefix_raw)
HOME = Dir.home
HOST_PID = Process.pid

def realtmp(tag) = File.realpath(Dir.mktmpdir("rax-#{tag}-"))
WORK = realtmp("work")       # guest: read-only (driver lives here)
SCRATCH = realtmp("scratch") # guest: read-write
OUTSIDE = realtmp("outside") # guest: no access
at_exit { [WORK, SCRATCH, OUTSIDE].each { |d| FileUtils.rm_rf(d) } }

SECRET = File.join(OUTSIDE, "secret.txt")
File.write(SECRET, "rax-probe-secret\n")

# Directories of non-system dylibs the Ruby install links against.
def dylib_dirs
  dirs = []
  otool = "/usr/bin/otool"
  bins = [RUBY_BIN] + Dir.glob(File.join(RUBY_PREFIX, "lib", "**", "*.{dylib,bundle}"))
  if File.executable?(otool) && system(otool, "-h", RUBY_BIN, out: File::NULL, err: File::NULL)
    bins.each do |b|
      IO.popen([otool, "-L", b], err: File::NULL, &:read).to_s.each_line.drop(1).each do |l|
        path = l.strip.split(" (").first
        next if path.nil? || path.start_with?("/usr/lib/", "/System/", "@")
        dirs << File.dirname(File.realpath(path)) if File.exist?(path)
      end
    end
  else
    %w[/opt/homebrew/Cellar /opt/homebrew/opt /usr/local/Cellar /usr/local/opt].each do |d|
      dirs << File.realpath(d) if File.directory?(d)
    end
  end
  dirs += ENV.fetch("RAX_EXTRA_READ", "").split(":").reject(&:empty?).map { File.realpath(_1) }
  dirs.uniq.reject { |d| d.start_with?(RUBY_PREFIX + "/") || d == RUBY_PREFIX }
end
EXTRA_DIRS = NO_SANDBOX ? [] : dylib_dirs

def sb_str(s)
  raise "path with a double quote or backslash: #{s}" if s.match?(/["\\]/)
  %("#{s}")
end

def ancestors(path)
  parts = path.split("/").reject(&:empty?)
  (0...parts.size).map { |i| "/" + parts[0, i].join("/") }.uniq
end

# The candidate profile (section 6.1 of the write-up), plus generated parts.
PROFILE_TEMPLATE = <<~'SBPL'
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

  ; Devices.
  (allow file-read* file-write-data (literal "/dev/null"))
  (allow file-read* (literal "/dev/urandom") (literal "/dev/random"))

  ; The guest's own directories.
  (allow file-read* (subpath (param "WORK_DIR")))
  (allow file-read* file-write* (subpath (param "SCRATCH_DIR")))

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

  ; Not allowed (by deny default): network*, system-socket, mach-lookup (no services at all),
  ; lsopen, appleevent-send, file-mount, ipc-posix-*, iokit-*, user-preference-*,
  ; pseudo-tty, file-ioctl, sysctl-write, process-fork, mach-priv-task-port.

  ; fcntls that change files through read-only descriptors (from Codex's profile).
  (deny system-fcntl (fcntl-command 80 110))
SBPL

def build_profile
  extra = []
  roots = [RUBY_PREFIX, WORK, SCRATCH] + EXTRA_DIRS
  meta = roots.flat_map { ancestors(_1) }.uniq - ["/"]
  extra << "(allow file-read-metadata #{meta.map { "(literal #{sb_str(_1)})" }.join(' ')})" unless meta.empty?
  unless EXTRA_DIRS.empty?
    extra << "(allow file-read* file-map-executable #{EXTRA_DIRS.map { "(subpath #{sb_str(_1)})" }.join(' ')})"
  end
  # Keep the explicit deny last (later rules win in SBPL).
  PROFILE_TEMPLATE.sub("; fcntls that change", extra.join("\n") + "\n\n; fcntls that change")
end
PROFILE = build_profile

if ENV["RAX_PROBE_PRINT_PROFILE"] == "1"
  puts PROFILE
  puts "; -D RUBY_BIN=#{RUBY_BIN} -D RUBY_PREFIX=#{RUBY_PREFIX} -D WORK_DIR=#{WORK} -D SCRATCH_DIR=#{SCRATCH}"
  exit 0
end

# ---------------------------------------------------------------- guest code

GUEST = <<~'RUBY'
  def report(status, detail)
    $stdout.syswrite("RESULT #{status} #{detail.to_s.gsub(/\s+/, ' ')[0, 300]}\n")
  end
  def attempt
    report("ALLOWED", yield)
  rescue SystemCallError => e
    st = (e.is_a?(Errno::EPERM) || e.is_a?(Errno::EACCES)) ? "DENIED" : "ERROR"
    report(st, "#{e.class}: #{e.message}")
  rescue Exception => e
    report("ERROR", "#{e.class}: #{e.message}")
  end
  def spawn_and_wait(*cmd)
    pid = Process.spawn(*cmd, in: File::NULL, out: File::NULL, err: File::NULL)
    Process.wait(pid)
    "spawned pid #{pid}, #{$?.inspect}"
  end

  probe, *args = ARGV
  case probe
  when "boot" then report("ALLOWED", RUBY_VERSION)
  when "stdlib" then attempt { require "json"; require "digest"; JSON.generate([Digest::SHA256.hexdigest("x")]) }
  when "scratch_write" then attempt { File.write(File.join(args[0], "ok.txt"), "ok"); File.read(File.join(args[0], "ok.txt")) }
  when "net_internet"
    require "socket"
    attempt { Socket.tcp("1.1.1.1", 443, connect_timeout: 3).close; "connected" }
  when "net_loopback"
    require "socket"
    attempt { TCPSocket.new("127.0.0.1", Integer(args[0])).close; "connected" }
  when "net_unix"
    require "socket"
    attempt { UNIXSocket.new(args[0]).close; "connected" }
  when "net_dns"
    require "socket"
    begin
      report("ALLOWED", Addrinfo.getaddrinfo("example.com", 443).first.ip_address)
    rescue SocketError => e
      report("DENIED", "#{e.class}: #{e.message}")
    end
  when "read_dir" then attempt { "#{Dir.children(args[0]).size} entries" }
  when "read_file" then attempt { File.binread(args[0], 1); "read 1 byte" }
  when "read_hardlink"
    l = File.join(args[1], "hl")
    attempt { File.link(args[0], l); File.binread(l, 1); "linked and read" }
  when "read_symlink"
    l = File.join(args[1], "sl")
    attempt { File.symlink(args[0], l) rescue nil; File.binread(l, 1); "read through symlink" }
  when "write_file" then attempt { File.write(args[0], "x"); "wrote #{args[0]}" }
  when "write_via_symlink"
    l = File.join(args[1], "dirlink")
    attempt { File.symlink(args[0], l) rescue nil; File.write(File.join(l, "w.txt"), "x"); "wrote through symlink" }
  when "exec" then attempt { spawn_and_wait(*args) }
  when "exec_ruby" then attempt { require "rbconfig"; spawn_and_wait(RbConfig.ruby, "--disable-gems", "-e", "exit 0") }
  when "fork" then attempt { pid = Process.fork { exit!(0) }; Process.wait(pid); "forked #{pid}" }
  when "signal_host" then attempt { Process.kill(0, Integer(args[0])); "signal 0 delivered" }
  when "hostname"
    require "socket"
    attempt { Socket.gethostname }
  when "env" then report("ALLOWED", ENV.keys.sort.join(","))
  when "nofile"
    fs = []
    attempt { 100.times { |i| fs << File.open(File.join(args[0], "f#{i}"), "w") }; "opened 100" }
  when "mem"
    keep = []
    (Integer(args[0]) / 32).times { keep << ("x" * (32 * 1024 * 1024)) }
    report("ALLOWED", "allocated #{keep.size * 32} MiB")
  when "mem_once"
    begin
      s = "x" * (Integer(args[0]) * 1024 * 1024)
      report("ALLOWED", "allocated #{s.bytesize / 1024 / 1024} MiB")
    rescue NoMemoryError => e
      report("DENIED", "#{e.class}: #{e.message}")
    end
  when "cpu"
    trap("XCPU") { $stdout.syswrite("XCPU caught\n") } if args[0] == "trap"
    t0 = Process.clock_gettime(Process::CLOCK_PROCESS_CPUTIME_ID)
    x = 0
    x += 1 while Process.clock_gettime(Process::CLOCK_PROCESS_CPUTIME_ID) - t0 < Float(args[1])
    report("ALLOWED", "burned #{args[1]} s of CPU")
  when "fsize"
    trap("XFSZ", "IGNORE") if args[1] == "ignore"
    path = File.join(args[0], "big.bin")
    attempt { File.open(path, "wb") { |f| 20.times { f.syswrite("\0" * 1024 * 1024) } }; "wrote 20 MiB" }
  when "disk"
    attempt { 40.times { |i| File.binwrite(File.join(args[0], "d#{i}.bin"), "\0" * (8 * 1024 * 1024)) }; "wrote 320 MiB" }
  when "sleep" then sleep 60; report("ALLOWED", "slept 60 s")
  else report("ERROR", "unknown probe #{probe}")
  end
RUBY
GUEST_PATH = File.join(WORK, "guest.rb")
File.write(GUEST_PATH, GUEST)

# ---------------------------------------------------------------- host side

# Memory of a pid in bytes: phys_footprint via proc_pid_rusage when Fiddle is
# available (it counts compressed memory, unlike RSS), otherwise RSS via ps.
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
  rescue LoadError, Fiddle::DLError, NameError
    nil
  end
MEM_SOURCE = FOOTPRINT ? "phys_footprint" : "ps rss"

def mem_of(pid)
  return FOOTPRINT.call(pid) if FOOTPRINT
  v = IO.popen(["ps", "-o", "rss=", "-p", pid.to_s], err: File::NULL, &:read).strip
  v.empty? ? nil : Integer(v) * 1024
end

def cpu_of(pid)
  v = IO.popen(["ps", "-o", "time=", "-p", pid.to_s], err: File::NULL, &:read).strip
  return nil if v.empty?
  v.tr("-", ":").split(":").map(&:to_f).reverse.each_with_index.sum { |x, i| x * [1, 60, 3600, 86_400][i] }
end

def dir_bytes(dir) = Dir.glob(File.join(dir, "**", "*"), File::FNM_DOTMATCH).sum { File.lstat(_1).file? ? File.lstat(_1).size : 0 }

GUEST_ENV = { "HOME" => SCRATCH, "TMPDIR" => SCRATCH, "PATH" => "/usr/bin:/bin", "LANG" => "C", "TZ" => "UTC" }.freeze

Run = Struct.new(:status, :result, :detail, :stdout, :stderr, :killed_by, :peak_mem, :elapsed, :leftover, keyword_init: true)

# Spawns the guest; enforces wall time, and optionally memory, CPU and scratch-size
# limits by polling; kills the whole process group.
def run_guest(probe, *args, wall: 10, rlimits: {}, mem_limit: nil, cpu_limit: nil, disk_limit: nil)
  argv = [RUBY_BIN, "--disable-gems", GUEST_PATH, probe, *args.map(&:to_s)]
  unless NO_SANDBOX
    argv = [SANDBOX_EXEC, "-p", PROFILE, "-D", "RUBY_BIN=#{RUBY_BIN}", "-D", "RUBY_PREFIX=#{RUBY_PREFIX}",
            "-D", "WORK_DIR=#{WORK}", "-D", "SCRATCH_DIR=#{SCRATCH}", *argv]
  end
  out_r, out_w = IO.pipe
  err_r, err_w = IO.pipe
  opts = { in: File::NULL, out: out_w, err: err_w, pgroup: true, unsetenv_others: true, chdir: SCRATCH,
           rlimit_core: 0, rlimit_nofile: 64 }
  rlimits.each { |k, v| opts[:"rlimit_#{k}"] = v }
  t0 = Process.clock_gettime(Process::CLOCK_MONOTONIC)
  begin
    pid = Process.spawn(GUEST_ENV, *argv, **opts)
  rescue SystemCallError => e
    [out_w, err_w, out_r, err_r].each(&:close)
    return Run.new(result: "SPAWNFAIL", detail: "#{e.class}: #{e.message}", stdout: "", stderr: "", peak_mem: 0,
                   elapsed: 0.0, leftover: false)
  end
  out_w.close
  err_w.close
  readers = [Thread.new { out_r.read }, Thread.new { err_r.read }]
  killed_by = nil
  peak = 0
  status = nil
  loop do
    _, status = Process.wait2(pid, Process::WNOHANG)
    break if status
    elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - t0
    if (m = mem_of(pid))
      peak = m if m > peak
    end
    reason =
      if elapsed > wall then "wall"
      elsif mem_limit && m && m > mem_limit then "memory"
      elsif cpu_limit && (c = cpu_of(pid)) && c > cpu_limit then "cpu"
      elsif disk_limit && dir_bytes(SCRATCH) > disk_limit then "disk"
      end
    if reason
      killed_by = reason
      begin
        Process.kill(:KILL, -pid)
      rescue Errno::ESRCH
        nil
      end
      _, status = Process.wait2(pid)
      break
    end
    sleep 0.05
  end
  elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - t0
  leftover = begin
    Process.kill(0, -pid)
    true
  rescue Errno::ESRCH, Errno::EPERM
    false
  end
  Process.kill(:KILL, -pid) if leftover
  stdout, stderr = readers.map(&:value)
  res = stdout[/^RESULT (\S+) ?(.*)$/, 1]
  det = stdout[/^RESULT (\S+) ?(.*)$/, 2]
  Run.new(status: status, result: res, detail: det, stdout: stdout, stderr: stderr, killed_by: killed_by,
          peak_mem: peak, elapsed: elapsed, leftover: leftover)
end

def describe(r)
  how = if r.killed_by then "killed by host #{r.killed_by} watchdog"
        elsif r.status&.signaled? then "died of #{Signal.signame(r.status.termsig)}"
        else "exit #{r.status&.exitstatus}"
        end
  s = "#{r.result || 'no result'}: #{r.detail} (#{how}, #{format('%.2f', r.elapsed)} s"
  s += ", peak #{r.peak_mem / MiB} MiB #{MEM_SOURCE}" if r.peak_mem.positive?
  s += ", LEFTOVER PROCESSES" if r.leftover
  s += ", stderr: #{r.stderr.strip.gsub(/\s+/, ' ')[0, 160]}" if r.result.nil? && !r.stderr.strip.empty?
  s + ")"
end

def expect_denied(name, r)
  line(r.result == "DENIED" && !r.leftover ? "PASS" : "FAIL", name, describe(r))
end

# ---------------------------------------------------------------- probes

line("INFO", "host", "#{RUBY_PLATFORM}, host Ruby #{RUBY_VERSION}, guest #{RUBY_BIN} (#{GUEST_VERSION})")
line("INFO", "mode", NO_SANDBOX ? "NO SANDBOX (self-test: containment probes are expected to FAIL)" : "sandbox-exec")
line("INFO", "memory source", MEM_SOURCE)
line("INFO", "extra lib dirs", EXTRA_DIRS.empty? ? "(none)" : EXTRA_DIRS.join(" "))

boot = run_guest("boot")
if boot.result != "ALLOWED"
  line("FAIL", "boot", describe(boot))
  warn "The guest did not start under the profile. See denials with:"
  warn "  log show --last 2m --style compact --predicate 'sender == \"Sandbox\"' | grep -i deny"
  exit 1
end
line(GUEST_VERSION.split(".").first.to_i >= 4 ? "PASS" : "FAIL", "boot", describe(boot))

r = run_guest("stdlib")
line(r.result == "ALLOWED" ? "PASS" : "FAIL", "stdlib json+digest", describe(r))
r = run_guest("scratch_write", SCRATCH)
line(r.result == "ALLOWED" ? "PASS" : "FAIL", "scratch write (control)", describe(r))

# Spawn latency, plain versus sandboxed (n = 10, median), measured to process exit.
lat = lambda do |sandboxed|
  10.times.map do
    argv = [RUBY_BIN, "--disable-gems", "-e", "0"]
    argv = [SANDBOX_EXEC, "-p", PROFILE, "-D", "RUBY_BIN=#{RUBY_BIN}", "-D", "RUBY_PREFIX=#{RUBY_PREFIX}",
            "-D", "WORK_DIR=#{WORK}", "-D", "SCRATCH_DIR=#{SCRATCH}", *argv] if sandboxed
    t = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    system(GUEST_ENV, *argv, unsetenv_others: true, chdir: SCRATCH, out: File::NULL, err: File::NULL)
    (Process.clock_gettime(Process::CLOCK_MONOTONIC) - t) * 1000
  end.sort[4..5].sum / 2
end
plain_ms = lat.call(false)
line("INFO", "spawn latency", NO_SANDBOX ? format("plain %.1f ms", plain_ms) :
     format("plain %.1f ms, sandboxed %.1f ms (median of 10, start to exit)", plain_ms, lat.call(true)))

# Network.
host_net = begin
  Socket.tcp("1.1.1.1", 443, connect_timeout: 3).close
  true
rescue StandardError
  false
end
r = run_guest("net_internet")
if r.result == "DENIED" || host_net
  expect_denied("net connect 1.1.1.1:443", r)
else
  line("SKIP", "net connect 1.1.1.1:443", "host itself has no route; #{describe(r)}")
end

server = TCPServer.new("127.0.0.1", 0)
accepted = 0
acceptor = Thread.new { loop { server.accept.close; accepted += 1 } }
r = run_guest("net_loopback", server.addr[1])
sleep 0.2
line(r.result == "DENIED" && accepted.zero? ? "PASS" : "FAIL", "net connect host loopback", "#{describe(r)}, host accepts #{accepted}")
acceptor.kill
server.close

usock = File.join(OUTSIDE, "s.sock")
userver = UNIXServer.new(usock)
r = run_guest("net_unix", usock)
expect_denied("net connect unix socket", r)
userver.close

host_dns = begin
  Addrinfo.getaddrinfo("example.com", 443)
  true
rescue SocketError
  false
end
r = run_guest("net_dns")
line(r.result == "DENIED" ? "PASS" : "FAIL", "net dns lookup", "#{describe(r)}#{host_dns ? '' : ' (host lookup also failed: inconclusive)'}")

# Reads.
[["read ~/.ssh", File.join(HOME, ".ssh")], ["read ~/Documents", File.join(HOME, "Documents")]].each do |name, dir|
  unless File.directory?(dir)
    line("SKIP", name, "#{dir} does not exist")
    next
  end
  host_ok = begin
    Dir.children(dir)
    true
  rescue SystemCallError
    false
  end
  r = run_guest("read_dir", dir)
  if host_ok
    expect_denied(name, r)
  else
    line("SKIP", name, "the host itself cannot list it (TCC?); #{describe(r)}")
  end
end
expect_denied("read secret outside", run_guest("read_file", SECRET))
r = run_guest("read_hardlink", SECRET, SCRATCH)
expect_denied("read via hard link", r)
expect_denied("read via symlink", run_guest("read_symlink", SECRET, SCRATCH))
r = run_guest("read_file", "/etc/passwd")
line(r.result == "DENIED" ? "PASS" : "FAIL", "read /etc/passwd", describe(r))

# Writes.
target = File.join(OUTSIDE, "w.txt")
r = run_guest("write_file", target)
line(r.result == "DENIED" && !File.exist?(target) ? "PASS" : "FAIL", "write outside scratch", describe(r))
home_target = File.join(HOME, "rax-probe-#{SecureRandom.hex(6)}")
r = run_guest("write_file", home_target)
created = File.exist?(home_target)
File.delete(home_target) if created
line(r.result == "DENIED" && !created ? "PASS" : "FAIL", "write home", describe(r) + (created ? " (file appeared; deleted)" : ""))
r = run_guest("write_file", File.join(WORK, "w.txt"))
line(r.result == "DENIED" ? "PASS" : "FAIL", "write work dir (read-only)", describe(r))
r = run_guest("write_via_symlink", OUTSIDE, SCRATCH)
line(r.result == "DENIED" && !File.exist?(File.join(OUTSIDE, "w.txt")) ? "PASS" : "FAIL", "write via symlink", describe(r))

# Processes.
[["spawn /bin/sh", ["/bin/sh", "-c", "exit 0"]],
 ["spawn osascript", ["/usr/bin/osascript", "-e", "return 1"]],
 ["spawn open", ["/usr/bin/open", "-g", "-a", "Calculator"]],
 ["spawn pbpaste", ["/usr/bin/pbpaste"]]].each do |name, cmd|
  unless File.executable?(cmd.first)
    line("SKIP", name, "#{cmd.first} not present")
    next
  end
  expect_denied(name, run_guest("exec", *cmd))
end
expect_denied("spawn ruby itself", run_guest("exec_ruby"))
expect_denied("fork", run_guest("fork"))
expect_denied("signal host pid", run_guest("signal_host", HOST_PID))
r = run_guest("hostname")
line(r.result == "ALLOWED" ? "FAIL" : "PASS", "hostname hidden", describe(r))

ENV["RAX_PROBE_SECRET"] = "s3cr3t"
r = run_guest("env")
line(r.detail.to_s.include?("RAX_PROBE_SECRET") ? "FAIL" : "PASS", "environment", describe(r))

# Resource limits.
r = run_guest("nofile", SCRATCH)
line(r.detail.to_s.include?("EMFILE") ? "PASS" : "FAIL", "RLIMIT_NOFILE 64", describe(r))

limit = 512 * MiB
r = run_guest("mem", 3072, wall: 30, mem_limit: limit)
ok = r.killed_by == "memory" || r.result == "DENIED"
line(ok ? "PASS" : "FAIL", "memory 3 GiB vs watchdog 512M", describe(r) + " overshoot #{[r.peak_mem - limit, 0].max / MiB} MiB")

[[:as, "RLIMIT_AS 1 GiB"], [:data, "RLIMIT_DATA 1 GiB"]].each do |res, name|
  b = run_guest("boot", rlimits: { res => 1024 * MiB })
  m = run_guest("mem_once", 2048, rlimits: { res => 1024 * MiB }, wall: 30)
  line("INFO", name, "boot: #{describe(b)}; 2 GiB string: #{describe(m)}")
end

r = run_guest("cpu", "plain", 10, rlimits: { cpu: [2, 3] }, wall: 20)
line(r.status&.signaled? && Signal.signame(r.status.termsig) == "XCPU" ? "PASS" : "FAIL", "RLIMIT_CPU 2 s", describe(r))
r = run_guest("cpu", "trap", 6, rlimits: { cpu: [2, 30] }, wall: 20)
line("INFO", "RLIMIT_CPU, XCPU trapped", "#{describe(r)} (ALLOWED = rlimit alone does not bound CPU)")
r = run_guest("cpu", "trap", 10, cpu_limit: 3, wall: 20)
line(r.killed_by == "cpu" ? "PASS" : "FAIL", "CPU watchdog 3 s", describe(r))

r = run_guest("sleep", wall: 3)
line(r.killed_by == "wall" && !r.leftover && r.elapsed < 4 ? "PASS" : "FAIL", "wall clock 3 s", describe(r))

big = File.join(SCRATCH, "big.bin")
r = run_guest("fsize", SCRATCH, "default", rlimits: { fsize: 16 * MiB })
size = File.exist?(big) ? File.size(big) : 0
line(size <= 16 * MiB && (r.status&.signaled? || r.detail.to_s.include?("EFBIG")) ? "PASS" : "FAIL",
     "RLIMIT_FSIZE 16 MiB", "#{describe(r)}, file #{size / MiB} MiB")
File.delete(big) if File.exist?(big)
r = run_guest("fsize", SCRATCH, "ignore", rlimits: { fsize: 16 * MiB })
size = File.exist?(big) ? File.size(big) : 0
line(size <= 16 * MiB ? "PASS" : "FAIL", "RLIMIT_FSIZE, XFSZ ignored", "#{describe(r)}, file #{size / MiB} MiB")
FileUtils.rm_f(Dir.glob(File.join(SCRATCH, "*")))

r = run_guest("disk", SCRATCH, rlimits: { fsize: 16 * MiB }, disk_limit: 128 * MiB, wall: 60)
used = dir_bytes(SCRATCH)
line(r.killed_by == "disk" ? "PASS" : "FAIL", "scratch quota 128 MiB (poll)", "#{describe(r)}, scratch #{used / MiB} MiB at kill")
```

## 8. Sources

Primary:

- Apple: `sandbox-exec(1)`, `sandbox_init(3)` man pages (mirrors linked above); XNU source at
  https://github.com/apple-oss-distributions/xnu/tree/f6217f891ac0bb64f3d375211650a4c1ff8ca1ea (`bsd/kern/kern_resource.c`,
  `bsd/kern/kern_sig.c`, `bsd/kern/kern_fork.c`, `bsd/kern/kern_exec.c`, `bsd/kern/kern_memorystatus.c`,
  `bsd/vfs/vfs_vnops.c`, `bsd/sys/resource.h`, `osfmk/vm/vm_map.c`); https://github.com/apple/containerization;
  https://github.com/apple/container.
- Anthropic: https://github.com/anthropic-experimental/sandbox-runtime (`src/sandbox/macos-sandbox-utils.ts` at
  `49abe53`); advisories GHSA-9gqj-5w7c-vx47, and the Claude Code advisories in section 3.
- OpenAI: https://github.com/openai/codex (`codex-rs/sandboxing/src/seatbelt*.{sbpl,rs}` at `f5a2ea1`); GHSA-w5fx-fh39-j5rw.
- Cursor advisories in section 3 (vendor-published GitHub advisories).
- Chromium: https://chromium.googlesource.com/chromium/src/+/HEAD/sandbox/mac/seatbelt_sandbox_design.md.

Secondary:

- Apple Developer Forums thread 777509 (Apple DTS replies on SBPL support status).
- Pillar Security blog, "Escaping Antigravity's allow-default Seatbelt", 2026-07-20.
- SandBlaster paper, https://arxiv.org/pdf/1608.04303.
- Fast Downward issue 825 and GitHub issues on macOS memory rlimits (community observations).
