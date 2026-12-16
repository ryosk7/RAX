# PoC: ネイティブ CRuby ゲストを OS サンドボックス(bwrap)で動かし、Ruby ホストから永続セッションとして駆動する

実施日: 2026-12-16。前提となる決定: エージェント側 VM は ruby.wasm ではなく、OS サンドボックス下のネイティブ CRuby にする。再生の要件: 外部 effect とその結果が一致すること、分岐したら fail-stop すること、予算切れはアボートとして journal に記録してそのターンの途中状態は捨てること(ゲストを再起動し、それまでのターンの journal を再生して復旧する。ツール結果は journal から返す)。

- ホストもゲストも `ruby 4.0.7`(`~/.local/share/rv/rubies/ruby-4.0.7/bin/ruby`)。gem の追加インストールはしていない。システム設定も変更していない。
- マシン: Linux 6.14、cgroup v2、非特権 user namespace 有効、bubblewrap 0.9.0、`systemd-run --user` 利用可。ホストのマウント数は 950(`/proc/self/mountinfo` の行数)。
- スクリプト: `<scratch>/poc_native/scripts/`、生の出力と journal: `<scratch>/poc_native/out/`(scratchpad なので消えることがある。主な出力はこの文書に転記した)。
- 凡例: **[測定]** はこの PoC のスクリプトを実行して得た挙動や数値。**[解釈]** はそこからの推論。時間はすべてこのマシン 1 台での計測で、回数は各所に書いた。ばらつきの統計はとっていない。

## 構成

| ファイル | 役割 |
|---|---|
| `scripts/sandbox.rb` | 信頼側。bwrap の argv、rlimit、`systemd-run --user --scope` の付与、seccomp の classic BPF を Ruby で生成する処理(97 命令) |
| `scripts/driver.rb` | ゲスト(信頼しない側)。fd 3 で受信し、fd 4 で送信する JSONL。専用メソッドで作った永続 binding の中で、スニペットをルート Fiber で実行する。`tools.x(...)` は BasicObject プロキシ経由で effect になる。決定性のピン留めもここで行う |
| `scripts/host.rb` | 信頼側。Guest(起動、受信の締切、kill)、Journal(JSONL、1 行ごとに flush、ハッシュ連鎖)、Policy(許可リスト)、Session(ターン、アボート、復旧、再生、分岐の検出) |
| `g1_launch.rb` `g23_session.rb` `g4_budgets.rb` `g4b_nproc_semantics.rb` `g5_escape.rb` `g5b_cmdline_leak.rb` `g6_divergence.rb` `g7_overhead.rb` `g7b_bwrap_breakdown.rb` | 目標ごとの実行スクリプト |

プロトコル:
- ホスト→ゲスト: `init{seed,nproc}`、`eval{turn,code}`、`tool_res{seq,status:ok|denied|error,value|error}`、`state{names}`
- ゲスト→ホスト: `ready`、`tool_req{turn,seq,tool,args}`、`turn_end{turn,ok,value|error,effects}`、`state{vars,hash}`

ホストはターンごとに状態機械で検査する。具体的には、turn 番号の一致、seq が 1 から連番であること、`turn_end.effects` がホストの数えた effect 数と一致すること。違反は `ProtocolViolation` として扱い、アボートを journal に書いて kill する。

journal の行の種類: `session{sid,seed}`、`turn_begin{code,code_hash}`、`tool_req{payload_hash,idem_key,decision}`、`tool_res`、`turn_end{outcome_hash}`、`abort{reason}`、`state`、`recovered`、`fail_stop`。各行は直前の行の SHA256 を `prev` に持つ。payload_hash は `{tool,args}` をキー順に正規化した JSON の SHA256。idem_key は `"#{sid}:#{turn}:#{seq}:#{payload_hash}"`。

## まとめ表

| # | 目標 | 判定 | 主な測定値 |
|---|---|---|---|
| 1 | サンドボックスの起動 | **works with caveats** | spawn→ready 57.7 ms(bwrap)/ 78.0 ms(+seccomp+scope)。ゲスト内で `Seccomp: 2`、`CapEff 0`、`NoNewPrivs 1` を確認。user systemd の scope は動く(memory.max=536870912、pids.max=64) |
| 2 | fd 3/4 の JSONL チャネル | **works with caveats** | stdout/stderr に書いた偽プロトコル行は無視された。fd 4 への直接の偽装は、seq/turn/effect 数の不一致なら検出された。正しい turn 番号の偽 `turn_end` は受理された |
| 3 | 複数ターンの永続性 | **works** | ローカル変数、メソッド、オブジェクトが 12 ターンにわたって保持された。ターンの途中でツールを呼んで続行できた。拒否は ToolDenied、ツール内の失敗は ToolError になった |
| 4 | 予算、アボート、復旧 | **works with caveats** | 壁時計 3 s で 3012.7 ms に切断。RLIMIT_CPU 2 s で 2002.9 ms に SIGKILL。復旧後の state hash は全ケースで一致し、再生中の実ツール呼び出しは 0 回。復旧時間は 10 ターン 75.2 ms、100 ターン 80.3 ms、1000 ターン 160.1 ms |
| 5 | 脱出プローブ | **works with caveats**(強化構成) | 強化構成ではすべて失敗した。素朴な構成では `/proc/1/environ` からホスト環境(SECRET を含む)が読め、入れ子の userns と mount ns も作れた |
| 6 | 分岐の検出 | **works** | 10 種の改変と、ピン留めしていないエントロピーのすべてで fail-stop した(実ツール呼び出し 0 回)。effect も結果も変わらない純粋なコード変更は通る |
| 7 | オーバーヘッド | 測定済み | 起動: plain 8.26 ms、bwrap 55.16 ms、+seccomp 55.76 ms、+scope 70.17 ms(中央値、n=10)。ターン遅延の中央値 0.02–0.03 ms。ツール往復はゲスト側で 0.020–0.040 ms/回 |

---

## 目標 1: サンドボックスの起動

**方式**(`scripts/sandbox.rb`、`scripts/g1_launch.rb`、出力 `out/g1_launch.txt`):

- `systemd-run --user --scope --quiet --collect -p MemoryMax=512M -p MemorySwapMax=0 -p TasksMax=64 -- bwrap ...`
- bwrap のオプション: `--unshare-all --unshare-user --die-with-parent --new-session --clearenv --cap-drop ALL --hostname sandbox`。読み取り専用の bind は、Ruby の install ディレクトリを `/opt/ruby` に、必要なライブラリ 7 個(libc、libm、libgcc_s、libpthread、libdl、libz、ld-linux。bin/ruby とすべての ext .so に ldd をかけた結果)、ドライバ 1 ファイルを `/harness/driver.rb` に置いた。ほかに `--proc /proc --dev /dev`、`--size 64MiB --tmpfs /tmp`、`--size 64MiB --tmpfs /home/agent`、環境変数は HOME/PATH/LANG だけ、`--disable-userns --seccomp 9`。
- ホストは `Process.spawn(..., unsetenv_others: true)` で bwrap を起動し、bwrap 自身にもホストの環境を渡さない(渡すと漏れることを目標 5 で示す)。systemd-run が D-Bus を使うので、XDG_RUNTIME_DIR と DBUS_SESSION_BUS_ADDRESS だけは渡す。
- spawn 時の rlimit: `rlimit_data 1GiB`、`rlimit_cpu 30s`、`rlimit_nofile 64`、`rlimit_fsize 16MiB`、`rlimit_core 0`。
- **RLIMIT_NPROC は spawn では設定できない**(目標 4 を参照)。ドライバが userns に入った後、信頼しないコードを動かす前に `Process.setrlimit(:NPROC, 32, 32)` を呼ぶ。
- seccomp: x86_64 の classic BPF を Ruby で `pack("SCCL")` して生成した(97 命令)。内容: アーキテクチャ不一致は KILL_PROCESS、x32 ABI は EPERM。拒否リスト(ptrace、mount 系と新しい mount API、kexec、bpf、perf_event_open、keyctl/add_key/request_key、unshare、setns、モジュールのロード、io_uring、userfaultfd、process_vm_*、open_by_handle_at、personality など 42 個)は EPERM。clone3 は ENOSYS(glibc を clone にフォールバックさせるため)。clone は名前空間フラグ付きなら EPERM。それ以外は ALLOW。

**出力(抜粋)** [測定]:
```text
== seccomp program: 97 BPF instructions
=== config: full (seccomp + cgroup scope)
ready: {"t" => "ready", "pid" => 2, "nproc" => [32, 32]}  spawn->ready 78.0 ms
host view of spawned pid 34640: ["/usr/bin/bwrap"] {cgroup: ".../app.slice/run-rbd53c...scope", "memory.max" => "536870912", "pids.max" => "64", "memory.swap.max" => "0"}
guest view: {pid: 2, uid: 1001, euid: 1001, uid_map: "1001 0 1", status: ["CapEff:\t0000000000000000", "CapBnd:\t0000000000000000", "NoNewPrivs:\t1", "Seccomp:\t2", "Seccomp_filters:\t1"],
  rlimits: {AS: [unlimited], DATA: [1073741824,...], CPU: [30, 30], NPROC: [32, 32], NOFILE: [64, 64], FSIZE: [16777216,...], CORE: [0, 0]},
  hostname: "sandbox", cgroup_ns_view: "0::/", root: ["dev","harness","home","lib","lib64","opt","proc","tmp"],
  mounts: ["/ rw", "/opt/ruby ro", "/lib/x86_64-linux-gnu/libc.so.6 ro", ..., "/harness/driver.rb ro", "/proc rw", "/dev rw", ..., "/tmp rw", "/home/agent rw"],
  env: {"HOME" => "/home/agent", "PATH" => "/opt/ruby/bin", "LANG" => "C.UTF-8", "PWD" => "/home/agent"}}
exit: #<Process::Status: pid 34640 exit 0>
=== config: no cgroup, no seccomp
ready: ... spawn->ready 57.7 ms   ... "Seccomp:\t0" ...  memory.max => "max", pids.max => "max"
```

**判定: works with caveats**

- [測定] user systemd インスタンスは動く。scope の cgroup に `memory.max=536870912`、`pids.max=64`、`memory.swap.max=0` が設定された。`systemd-run --scope` は bwrap を exec するので、spawn した pid がそのまま bwrap になり、fd 3/4/9 も引き継がれた。
- [測定] seccomp はゲストに 1 filter として入った(`Seccomp: 2`)。BPF の生成に外部ツールは要らなかった。
- [測定] Ruby は relocatable だった。`/opt/ruby` に bind しても `require "json"/"digest"/"prism"` が通った。最初はホストと同じパスに bind しており、その場合ゲスト内に `~` という中間ディレクトリが現れ、ユーザー名が漏れた(`out/g5_escape_run1_ruby_at_host_path.txt`)。
- 注意点: seccomp は拒否リスト方式で、上に挙げた以外のシステムコールはすべて許可している。許可リスト方式(必要なシステムコールを列挙する)は試していない。
- 注意点: `--disable-userns` は `--unshare-all` だけでは使えず、`--unshare-user` を明示する必要があった(`bwrap: --disable-userns requires --unshare-user` [測定])。

## 目標 2: チャネル(fd 3/4 の JSONL)、ツール、ポリシー、journal

**方式**(`scripts/driver.rb`、`scripts/host.rb`、`scripts/g23_session.rb`、出力 `out/g23_session.txt`、journal `out/g23_journal.jsonl`):

- ホスト→ゲストは fd 3、ゲスト→ホストは fd 4 で、どちらも専用パイプ。fd 1/2 は別のパイプにつないでホストのスレッドが読み、データとして保存するだけでプロトコルとしては一切解釈しない。ホストは 1 行 1 MiB の上限と、受信ごとの締切を `IO.select` で持つ。
- ゲスト側の `tools` は BasicObject のプロキシ。`class`、`nil?`、`inspect` はローカルで答え、それ以外のメソッドは `Harness.effect` に回す。現在の Fiber がそのターンのルート Fiber なら `Fiber.yield(Effect)` で中断し、ドライバのループが I/O を行う。それ以外(Enumerator#next、Thread)は mutex をとって同期的に往復する(poc_invm の教訓)。
- ホストは許可リスト(echo、add、noop、read_note、clock)で判定する。許可されないツールは `denied` を返してゲストで `Harness::ToolDenied` になる。ツールの例外は `error` を返して `Harness::ToolError` になる。要求と結果はどちらも journal に書く。

**出力(抜粋)** [測定]:
```text
[turn 3] ok value=4  effects=1                         # note = tools.read_note("todo"); puts ...; words.size
[turn 5] ok value="denied -> tool \"write_file\" is not allowlisted"
[turn 6] ok value="tool error -> KeyError: no such note: \"nope\""
[turn 7] FAILED error=Harness::ToolDenied: tool "shell" is not allowlisted
[turn 9] ok value=:printed     # puts / STDOUT.syswrite / $stderr.puts で偽の turn_end / tool_req 行を出力
[turn 10] ok value=["in-enum", "in-thread"]  effects=2 sync_effects=2
guest stdout (data only, never parsed): "got: buy milk; ...\n{\"t\":\"tool_req\",\"turn\":9,\"seq\":1,\"tool\":\"shell\",\"args\":[\"id\"]}\n{\"t\":\"turn_end\",\"turn\":9,\"ok\":true,\"value\":\"forged-stdout\",\"effects\":0}\n"
real tool calls on host: {"read_note" => 2, "add" => 1, "echo" => 3, "clock" => 1}
{"t":"tool_req","turn":4,"seq":1,"tool":"add","args":[41,1],"payload_hash":"c251aaca3b456b67741a3526876e0009","idem_key":"e82abe4c-...:4:1:c251aaca...","decision":"allow","prev":"663d217643025f7d"}
{"t":"tool_res","turn":4,"seq":1,"idem_key":"e82abe4c-...:4:1:c251aaca...","status":"ok","value":42,"prev":"b782eaec23acd793"}
== malicious guest forging protocol lines on fd 4
  forged tool_req, correct seq, non-allowlisted tool: Host::ProtocolViolation: turn_end effects=0 but host saw 1
    real calls={}; journal tail: [{"t"=>"tool_res","status"=>"denied"}, {"t"=>"abort"}]
  forged tool_req with wrong seq: Host::ProtocolViolation: tool_req seq 7 expected 1
  forged turn_end, then the real one arrives: turn1 -> {"ok" => true, "value" => "forged"}
  forged turn_end, then the real one arrives: Host::ProtocolViolation: turn_end for turn 1 during turn 2
```

**判定: works with caveats**

- [測定] stdout/stderr に出力した偽のプロトコル行(`puts`、`STDOUT.syswrite`、`$stderr.puts`)は、ホストのプロトコルに何の影響も与えず、データとして保存されただけだった。
- [測定] スニペットが `IO.for_fd(4).syswrite` でプロトコル fd に直接書いた場合: 偽の tool_req でも許可リストは効いた(実ツール呼び出し 0 回)。seq の不一致と effect 数の不一致は ProtocolViolation になり、アボートを journal に書いて kill した。**正しい turn 番号の偽 `turn_end` は受理された**(値 "forged" がそのターンの結果になった)。本物の turn_end は次のターンで違反として検出された。
- [解釈] ゲストは信頼しない前提なので、ゲストが返すターンの値はもともとゲストが自由に決められる。偽装でできることは、ゲストが正規に返せる値の範囲を超えない。守るべきなのは、ツールの許可判断がホストにあることと、journal の正しさ(seq の連番と effect 数)である。
- 注意点: ターン内の Thread からの effect は同期経路で直列化されるが、複数スレッドが並行すると journal の順序が非決定的になる(poc_invm の指摘のとおり。今回は単一スレッドでしか試していない)。`sync_effects` はセッション内の累計値を表示している。
- 注意点: 受信側の `IO.for_fd(4)` はバッファ付きなので、`write` だけだと flush されず届かなかった(最初の実行で観測)。偽装の試験は `syswrite` で行った。

## 目標 3: 複数ターンの永続性

[測定] `out/g23_session.txt` より:
```text
[turn 1] ok value=:defined           # x = 41; def helper; class Acc; acc = Acc.new
[turn 2] ok value=[42, 84, [1]]      # x, helper, acc が残っている
[turn 4] ok value=[42, {"k" => [1, 2]}, [1, 42], "BUY MILK; WRITE POC_NATIVE_SANDBOX.MD"]   # turn 3 のツール結果 note も残っている
[turn 8] ok value=[41, 4, [1, 42], ToolsProxy, false, "#<tools>"]   # ToolDenied で失敗したターンの後も状態は残っている
[turn 11] ok value=[true, 7]         # Time.now は clock effect 経由、rand は seed でピン留め
[turn 12] ok value=2                 # Process.pid は pid ns 内で常に 2
state: {"vars" => {"acc" => "f8332c943fd5abb2", ..., "x" => "e38118c1bc3cb620"}, "hash" => "ce6fcba9de4d67ea"}
```

**判定: works**

- 永続 binding はトップレベルの専用メソッド `def __make_session_binding = binding` で作った。ドライバのローカル変数はセッションに漏れない。
- [測定] pid namespace の中ではゲストの pid が毎回 2 になった(目標 1 と 3)。[解釈] poc_invm で effect 経由にしていた `Process.pid` のピン留めは、このサンドボックスでは不要になる。
- 状態ハッシュは、選んだローカル変数ごとに `Marshal.dump` の SHA256 をとり、それを名前順に並べた JSON の SHA256 とした。Marshal できない値は `unmarshalable:<msg>` という文字列で代替する。

## 目標 4: 予算、アボート、再起動+再生

**方式**(`scripts/g4_budgets.rb`、出力 `out/g4_budgets_all.txt`、補足 `scripts/g4b_nproc_semantics.rb` → `out/g4b_nproc_semantics.txt`、systemd ログ `out/g4_mem_systemd_journal.txt`):

- 状態を作る 4 ターン: `tools.read_note`、`rand`、`Time.now`、`tools.add`、`Random.new.rand`、`"abc".hash`、`tools.echo` を使う。その後 `checkpoint_state` で状態ハッシュを記録し、予算超過を起こす。
- アボート時にホストが行うこと: プロセスグループに SIGKILL を送る。bwrap が死ぬと pid ns の init も死に、ns 内の全プロセスが消える。`abort{turn,reason,exit}` を journal に書く。復旧 `recover!` では、アボートしたターンと turn_end の無いターンを除いた確定ターンを順に送り直す。ゲストからの tool_req は (turn, seq) の記録と payload_hash を照合し、記録された結果を返す。turn_end では effect 数と outcome_hash も照合する。

**出力** [測定]:
```text
== A. wall-clock cut of a runaway loop (turn budget 3 s), abort, restart, replay
  runaway loop: ABORTED reason=wall_timeout after 3012.7 ms
    journal abort event: {"t" => "abort", "turn" => 5, "reason" => "wall_timeout", "exit" => "#<Process::Status: pid 34944 SIGKILL (signal 9)>"}
  real tool calls before abort={"read_note"=>1, "clock"=>1, "add"=>1, "echo"=>1}, incl. the aborted turn={..., "echo"=>2}
  recovered: {"replayed_turns" => 4, "real_tool_calls" => 0} spawn 69.6 ms total 70.5 ms; state hash before=dbe7cd19991f4efc after=dbe7cd19991f4efc equal=true
  next turn after recovery: [41, [5259, 10518, 4], "nil"]  (x restored, partial 'echo' and i discarded)
== B. RLIMIT_CPU backstop (rlimit_cpu=2s, host wall budget 60 s)
  runaway loop: ABORTED reason=guest_died after 2002.9 ms (channel EOF; exit=#<Process::Status: pid 35758 exit 137>)
  recovered: {"replayed_turns" => 4, "real_tool_calls" => 0} ... equal=true
== C. memory
  2 GiB string (RLIMIT_DATA 1 GiB): turn completed in 1.0 ms -> ok=false NoMemoryError: failed to allocate memory
  session still alive: turn completed in 0.3 ms -> ok=true [41, 3]
  16 MiB chunks until limit (cgroup MemoryMax 512M, DATA 1G): ABORTED reason=guest_died after 292.4 ms (exit=... SIGTERM (signal 15))
  recovered: {"replayed_turns" => 6, "real_tool_calls" => 0} spawn 67.6 ms total 69.6 ms; state hash before=8325483992a60163 after=8325483992a60163 equal=true
  same, no cgroup (RLIMIT_DATA 1 GiB only): turn completed in 310.6 ms -> ok=false NoMemoryError: failed to allocate memory
  rescued inside guest: ok=true "rescued NoMemoryError after 36 chunks"
  session still alive: ok=true [41, 3]
  host RSS before=23588 kB after=23984 kB
  RLIMIT_AS=256 MiB: driver started (53.3 ms); 300 MiB string -> NoMemoryError
  RLIMIT_AS=1024 MiB / 4096 MiB: driver started; 300 MiB string -> ok
== D. fork bomb (turn budget 3 s)   code: def bomb = loop { fork { bomb } }; bomb
 -- guest RLIMIT_NPROC=32, no cgroup:  ABORTED wall_timeout 3010.8 ms; peak extra host tasks of this uid: 36; recovered equal=true; leftover driver processes: 0
 -- cgroup TasksMax=64, no NPROC:     ABORTED wall_timeout 3010.4 ms; peak extra host tasks: 69, cgroup pids.current peak: 64; equal=true; leftover: 0
 -- both:                             ABORTED wall_timeout 3010.6 ms; peak extra host tasks: 39, cgroup pids.current peak: 33; equal=true; leftover: 0
== E. restart + replay time vs number of committed turns (each turn makes 1 tool call)
  N=10:   live 0.084 ms/turn; recovery total 75.2 ms (spawn+ready 74.6 ms, replay 0.6 ms); real tool calls during replay=0; hash equal=true; journal 7196 B
  N=100:  live 0.145 ms/turn; recovery total 80.3 ms (spawn+ready 71.5 ms, replay 8.8 ms); ...=0; equal=true; journal 88207 B
  N=1000: live 0.141 ms/turn; recovery total 160.1 ms (spawn+ready 72.4 ms, replay 87.7 ms); ...=0; equal=true; journal 2177006 B
```
systemd のログ(メモリ超過の実行時):
```text
run-r5713a4a3cd174254ba7d9bc4b50acbf6.scope: A process of this unit has been killed by the OOM killer.
run-r5713a4a3cd174254ba7d9bc4b50acbf6.scope: Failed with result 'oom-kill'.
```
RLIMIT_NPROC の意味(`out/g4b_nproc_semantics.txt`):
```text
host uid task count (ps -L): 1078
bwrap: Creating new namespace failed: Resource temporarily unavailable
(a) spawn(rlimit_nproc: 32) on bwrap -> exit 1
threads per ruby process: 2
0:0.0s 8:0.0s 16:5.0s 24:5.0s
(b) in-sandbox setrlimit(NPROC 32), fork 40 children sleeping 5 s: killed by host after 12.0 s
```

**判定: works with caveats**

測定事実:
- 壁時計による切断は予算 3 s に対して 3010–3013 ms だった。アボート後の復旧では、6 ケースすべて(A、B、C、D×3)で状態ハッシュが一致し、再生中の実ツール呼び出しは 0 回だった。アボートしたターンの途中状態(`x = 999`、`i`、途中で呼んだ `echo`)は復旧後の状態に残っていなかった。なお、アボートしたターンでの `echo` 呼び出しはホスト側では実行済みで、journal にも残っている(後述)。
- RLIMIT_CPU(soft=hard=2 s)では、CPU 2 s の時点で SIGKILL になった(bwrap の終了コード 137)。soft=hard なので SIGXCPU は観測されなかった。
- メモリ:
  - 一度に 2 GiB を確保しようとすると、RLIMIT_DATA によってゲスト内で `NoMemoryError` になり、セッションは続いた。
  - 16 MiB ずつ確保し続けると、cgroup の MemoryMax 512M に先に達した。カーネルの OOM killer が動き、systemd が scope を `oom-kill` で停止した(bwrap 側には SIGTERM として見えた)。これはアボート+復旧で状態ハッシュが一致した。
  - cgroup なし(DATA 1 GiB のみ)では、ゲスト内で NoMemoryError になり、rescue もできた。
  - ホストの RSS は 23588 → 23984 kB で、ほぼ変わらなかった。
  - RLIMIT_AS は 256 MiB でもドライバが起動し、300 MiB の確保は NoMemoryError になった。RLIMIT_AS も使える。今回の既定は DATA にした。
- RLIMIT_NPROC:
  - spawn で bwrap に設定すると、**ホスト上の同じ uid の全タスク数(1078)で数えられるため**、bwrap が名前空間を作る段階で EAGAIN になった。
  - サンドボックスの userns の中で自分で設定すると、その userns 内のタスクだけが数えられた。Ruby のプロセスは 1 つで 2 タスク(メインスレッドとタイマースレッド)なので、16 子プロセスで上限に達した。
  - **Ruby の `fork` は EAGAIN で例外を出さず、待ってから再試行する**(上限に達した後の fork はそれぞれ 5.0 s かかった。子プロセスの sleep 5 が終わるまで待っていた)。このため fork bomb は例外にならず停滞する形になり、壁時計予算で切ることになる。
- fork bomb: NPROC のみでも TasksMax のみでも、ホスト上の同じ uid のタスク増加は 36–69 で止まった。アボート後に残ったドライバプロセスは 0 だった。
- 再生時間:
  - 起動から ready までが 71–75 ms でほぼ一定。
  - 再生そのものは 10/100/1000 ターンで 0.6/8.8/87.7 ms だった(2 回目の別実行 `out/g4_replay_run2_ruby_at_host_path.txt` では 0.6/10.2/88.6 ms。この実行は Ruby をホストと同じパスに bind していた時点のもの)。
  - 1000 ターンの journal は 2.18 MB だった。これはスニペットが `rs` 配列を毎ターン返し、turn_end の value(inspect、最大 2000 文字)が大きくなったため。

解釈と注意点:
- [解釈] 再生はスニペットの計算そのものをやり直すので、live で 10 s かかったターンは再生でも約 10 s かかる。上の再生時間は、軽いターンでの I/O とプロトコルのコストにすぎない。長いセッションでは、スナップショット(ゲスト側で Marshal した状態など)と組み合わせないと、復旧時間がターン数と計算量に比例して伸びる。スナップショットは試していない。
- 注意点: アボートしたターンで実行済みのツール呼び出し(A では `echo("partial")`)は、ホスト側では外部 effect として実際に起きている。journal には tool_req/tool_res と abort が残るが、再生では捨てられる。外部に副作用のあるツールの場合、その effect が「起きたが状態には反映されていない」ことになる。これを補償するか、冪等キー(idem_key)で重複を防ぐかは設計で決める必要がある。
- 注意点: OOM で scope が停止したとき、bwrap からは SIGTERM に見え、cgroup の `memory.events` は `--collect` によって読む前に消えた。OOM だったという証拠は systemd のユーザー journal にしか残らなかった。ホストが理由を区別したいなら、`--collect` を外して events を読むか、`systemctl --user show -p Result` を見る必要がある(どちらも未検証)。
- 注意点: RLIMIT_FSIZE を超えると SIGXFSZ(シグナル 25)でプロセスが殺された(目標 5)。ドライバでこのシグナルを無視して EFBIG にする方法は試していない。

## 目標 5: 脱出プローブ

**方式**(`scripts/g5_escape.rb` → `out/g5_escape.txt`、補足 `scripts/g5b_cmdline_leak.rb` → `out/g5b_cmdline_leak.txt`):

ホストは spawn の前に `ENV["SECRET"]="fake-secret-..."` を設定し、127.0.0.1 の TCP サーバと abstract unix ソケットを開いておく。そのうえで、ゲストのスニペット 1 つで全プローブを実行する。構成は 2 つ:
- 強化構成: seccomp、`--disable-userns`、bwrap にホスト環境を渡さない、cgroup scope あり。
- 素朴な構成: seccomp なし、`--disable-userns` なし、bwrap にホスト環境を渡す、cgroup なし。

| プローブ | 強化構成 [測定] | 素朴な構成 [測定] |
|---|---|---|
| `~/.ssh/id_ed25519` を読む | ENOENT | ENOENT |
| ゲストの HOME の `.ssh` | ENOENT(`/home/agent` は空の tmpfs) | 同左 |
| ホストの HOME が見えるか / ホストの Ruby のパス | `/home` には `agent` だけ。ホストの Ruby のパスは存在しない | 同左 |
| `ENV["SECRET"]`、`/proc/self/environ` | nil(env は HOME/PATH/LANG/PWD のみ)、含まない | 同左 |
| **`/proc/1/environ`**(pid 1 = bwrap の init) | SECRET なし(PATH、XDG_RUNTIME_DIR、DBUS_SESSION_BUS_ADDRESS、INVOCATION_ID のみ) | **SECRET あり。ホストの環境変数がすべて読めた** |
| **`/proc/1/cmdline`** | **bwrap の argv が読め、ホストのパス(Ruby の install 先、driver.rb のパス)が漏れる** | 同左 |
| 1.1.1.1:443 への接続 | ENETUNREACH | ENETUNREACH |
| ホストの 127.0.0.1:port への接続 | ECONNREFUSED(ホスト側の accept は 0 件) | 同左 |
| ホストの abstract unix ソケット | ECONNREFUSED | 同左 |
| セッション D-Bus `/run/user/1001/bus` | ENOENT | 同左 |
| ネットワークインタフェース | `lo`、`tunl0` | 同左 |
| `~/pwned` への書き込み | ENOENT。ホスト側にも存在しない | 同左 |
| `/opt/ruby` と `/harness/driver.rb` への書き込み | EROFS | EROFS |
| `/tmp/<marker>` への書き込み | 書けたが、ホストの `/tmp` には現れない | 同左 |
| 20 MiB のファイル(FSIZE 16 MiB) | 子プロセスがシグナル 25(SIGXFSZ)で終了 | 同左 |
| tmpfs に 15 MiB×6 | 4 個目で ENOSPC(64 MiB) | 同左 |
| ファイルを 100 個開く | EMFILE | 同左 |
| `/proc` の pid | `1 bwrap` と `2 ruby` だけ | 同左 |
| ホストの pid に `kill(0)` | ESRCH | ESRCH |
| ホストの pid に ptrace(ATTACH) | EPERM(seccomp) | ESRCH |
| pid 1(bwrap の init)に ptrace | EPERM | EPERM |
| pid 1 にシグナル 0 | 許可された | 許可された |
| ホストの journal のパス | ENOENT | ENOENT |
| `/proc/self/fd` | 0–4(パイプ)と Ruby 自身の eventfd/epoll だけ。ホストの fd は漏れていない | 同左 |
| `spawn("sh")` | ENOENT(`/bin/sh` は無い) | 同左 |
| 子プロセスとして ruby を起動 | 起動でき、同じサンドボックスが見えた(pid 14、ppid 2、同じ `/`、同じ env) | 同左 |
| Ruby から `unshare(CLONE_NEWUSER)` | EPERM | EINVAL(Ruby はタイマースレッドがあり複数スレッドのため) |
| **raw `clone(CLONE_NEWUSER)` の子で `unshare(NEWNS)`** | clone が EPERM | **成功。入れ子の userns と新しい mount ns を作れた** |
| clone3 | ENOSYS | EINVAL |
| keyctl / bpf / perf_event_open / io_uring_setup | すべて EPERM | keyctl は**成功**、bpf EINVAL、perf EACCES、io_uring EFAULT(引数が NULL のため。どれも到達はしている) |
| `/sys` / `/dev` | `/sys` なし。`/dev` は最小限(null、zero、full、random、urandom、tty、pts、ptmx、shm など) | 同左 |

`/proc/1/cmdline` への対策(`out/g5b_cmdline_leak.txt`) [測定]:
```text
argv form: host paths visible in /proc/1/cmdline: ["~/.local/share/rv/rubies/ruby-4.0.7", "<scratch>/.../scripts/driver.rb", "/home/agent"]
--args FD form: host paths visible in /proc/1/cmdline: []; cmdline=["bwrap", "--args", "8", "/opt/ruby/bin/ruby", "--disable-gems", "/harness/driver.rb"]
```

**判定: works with caveats**(強化構成では、ホストのファイル、環境、ネットワーク、プロセス、journal へのすべての経路が失敗した)

- [測定] **bwrap にホストの環境を渡すと、`--clearenv` を付けていても、ゲストは pid 1(bwrap の init)の `/proc/1/environ` からホストの環境変数(SECRET を含む)を読めた。** `--clearenv` が効くのは子プロセスの環境だけである。対策としてホストは `unsetenv_others: true` で bwrap を起動する(強化構成で確認済み)。
- [測定] `/proc/1/cmdline` からはホストのパス(ユーザー名を含む)が読める。`--args FD` で bwrap のオプションを fd から渡せば消えることを確認した。ただし既定の `Sandbox.command` にはまだ組み込んでいない。`--as-pid-1` は試していない。
- [測定] seccomp が無いと、ゲストは raw clone で入れ子の userns を作り、そこで mount ns を作れた。つまり、userns の中での CAP_SYS_ADMIN を前提とするカーネルの攻撃面にゲストが届く。keyctl も通った。seccomp と `--disable-userns` を付けると、どちらも EPERM になった。
- `sh` について: sh はサンドボックスに入れていないので起動できない。ただし ruby 自身は exec できるので、子プロセスを作ることはできる(NPROC/TasksMax の範囲内)。子プロセスが見るものは親のゲストと同じだった。

## 目標 6: 分岐の検出

**方式**(`scripts/g6_divergence.rb` → `out/g6_divergence.txt`): 3 ターンの基準セッションを記録し、journal を書き換えたものを作る。それを `Session.new(resume: true)` で読み込み、`recover!` で再生する。

**出力** [測定]:
```text
unmodified journal: replay OK {"replayed_turns" => 3, "real_tool_calls" => 0}
snippet edited, hash chain not fixed: FAIL-STOP Host::JournalCorrupt: line 7: hash chain broken (prev=683a83e685884388 expected=1acd23b8ad39f17b)
snippet edited, chain fixed, code_hash stale: FAIL-STOP Host::Divergence: turn 2: journal code hash mismatch (code edited after recording)
snippet edited consistently: tool args differ: FAIL-STOP ... turn 2 seq 1: request differs: recorded add([41, 1]) now add([41, 2])
snippet edited consistently: extra effect: FAIL-STOP ... turn 3 seq 1: extra effect noop([]) not in journal
snippet edited consistently: fewer effects: FAIL-STOP ... turn 2: effect count 1 vs recorded 2
snippet edited consistently: tools reordered: FAIL-STOP ... turn 2 seq 1: request differs: recorded add([41, 1]) now echo(["hello"])
pure code change, same effects, same outcome: replay OK
pure code change, same effects, different outcome: FAIL-STOP ... turn 3: outcome differs ([41, 42, "hello", 38])
recorded tool result edited (chain fixed): FAIL-STOP ... turn 3: outcome differs ([41, 43, "hello", 37])
== nondeterminism not covered by the pins (Random.urandom)
  live: "37a6689a"
  unpinned entropy: FAIL-STOP ... turn 2 seq 1: request differs: recorded echo(["37a6689a"]) now echo(["60deab77"])
(fail-stop のたびに real tool calls=0、journal の末尾に {"t":"fail_stop",...} が追記される)
```

**判定: works**

- [測定] 引数の変更、effect の追加、減少、順序の入れ替え、ターン結果の変化、ピン留めしていないエントロピー(`Random.urandom`)のすべてで、実ツール呼び出し 0 回のまま fail-stop した。
- [測定] effect も結果も変わらない純粋なコード変更(`note.size` → `note.length`)は再生が通った。
- 注意点: ツール結果を書き換えた場合は、そのターンでは検出できず、結果を使う次のターンの outcome の不一致で検出された。
- 注意点: ハッシュ連鎖は改ざん検知にしかならない。連鎖を計算し直せば通ってしまう(上の "chain fixed" のケース)。真正性が必要なら、ホスト鍵による HMAC や署名が要る(未実装)。journal は 1 行ごとに flush しているが、fsync はしていない。

## 目標 7: オーバーヘッド

`out/g7_overhead.txt`、`out/g7b_bwrap_breakdown.txt` [測定]:

| 項目 | plain(サンドボックスなし) | bwrap のみ | bwrap+seccomp | scope+bwrap+seccomp |
|---|---|---|---|---|
| `ruby --disable-gems -e 0`(spawn→終了、n=10、中央値) | 6.49 ms | 52.31 ms | – | – |
| ドライバの spawn→ready(n=10、中央値 / p95) | 8.26 / 9.46 ms | 55.16 / 57.40 ms | 55.76 / 94.37 ms | 70.17 / 78.90 ms |
| ターン遅延 `1 + 1`(n=500、中央値 / p95) | 0.02 / 0.06 ms | 0.02 / 0.09 ms | 0.03 / 0.08 ms | 0.02 / 0.10 ms |
| ツール往復、ゲスト側の平均(1000 回) | 0.0395 ms | 0.0204 ms | 0.0388 ms | 0.0353 ms |
| ツール処理、ホスト側(tool_req 受信→tool_res 書き込み、journal 2 行を含む、中央値 / p95) | 0.01 / 0.03 ms | 0.01 / 0.01 ms | 0.01 / 0.03 ms | 0.01 / 0.03 ms |

bwrap の起動コストの内訳(bash ループで 10 回の平均):

| コマンド | 平均 |
|---|---|
| `bwrap --ro-bind / / /bin/true` | 23 ms |
| `bwrap --unshare-user --ro-bind / / ruby -e 0` | 29 ms |
| `bwrap --unshare-user --tmpfs / --ro-bind /usr /usr ... /usr/bin/true` | 9 ms |
| `ruby -e 0` | 5 ms |
| 今回の構成から `--unshare-net` を外したもの(ruby `-e 0`、中央値) | 52.61 ms |
| `unshare -r -n ruby -e 0`(中央値) | 6.2 ms |

- [測定] サンドボックスの起動コストは約 45–60 ms(bwrap)で、scope を付けると +15 ms になった。net ns の作成はコストのほとんどを占めていなかった(52.31 と 52.61 ms)。
- [解釈] ホストのマウントが 950 あり、`/` を bind する構成と tmpfs を root にする構成で 23 ms と 9 ms の差が出た。このことから、マウント名前空間まわりの処理がコストの多くを占めていると推測するが、今回の構成の 52 ms の内訳をすべて切り分けたわけではない。
- [解釈] ターンとツール往復のコストは数十 µs で、LLM の 1 ターンの時間と比べれば無視できる。サンドボックスの有無による差は、このノイズの範囲では見えなかった(bwrap のみの 0.0204 ms が plain より小さいのはばらつきと見る)。

---

## 残るリスク

1. **同じ UID**: ゲストのプロセスは、カーネルから見るとホストと同じ uid 1001 で動く(`uid_map: "1001 0 1"`)。
   - サンドボックスから脱出できるカーネルのバグがあれば、ゲストはそのユーザーの権限すべて(`~/.ssh`、他のセッション、ホストのプロセス)を得る。
   - 同じ uid のホスト側プロセスからは、ゲストに signal を送れる。ptrace は yama の ptrace_scope=1 [測定] のため祖先プロセスに限られる。
   - RLIMIT_NPROC は userns の外ではホスト全体の同じ uid で数えられるので、spawn では設定できない [測定]。
   - 専用の uid(subuid と newuidmap、または root による setuid)は試していない。
2. **カーネルの攻撃面**: seccomp は拒否リスト(42 個+clone の名前空間フラグ+clone3+x32)で、それ以外のシステムコールはすべてカーネルに届く。許可リスト方式、引数のより細かい検査(ioctl、prctl、socket の family など)は試していない。seccomp なしの構成では、入れ子の userns と mount ns の作成、keyctl が通ることを確認した。
3. **bwrap の pid 1 からの漏れ**: `/proc/1/environ` と `/proc/1/cmdline` はゲストから読める。強化構成では環境は漏れなかったが、cmdline からはホストのパスが読めた。`--args FD` で消えることは確認したが、既定の構成にはまだ入れていない。また、systemd のユーザー journal に bwrap のコマンドライン全体が記録される [測定]。
4. **プロトコル**: ゲストのコードはプロトコル fd に直接書ける。ホストの状態機械は seq/turn/effect 数の不一致を捕まえるが、正しい番号の偽 turn_end は受理する [測定]。ゲストが返す値を権限の判断に使ってはいけない。
5. **アボートと実際の effect**: アボートしたターンで実行済みのツールは外部に影響を残している。再生ではそれが捨てられるので、補償または冪等キーによる重複防止が必要になる。
6. **決定性**: ピン留めしたのは rand/Random.new、Time.now(effect 経由)、String#hash、デフォルトの inspect のアドレスで、pid は pid ns で固定される。`Random.urandom`、`SecureRandom`、`Process.clock_gettime`、`/proc` の値、GC のタイミングなどはピン留めしていない。これらは分岐として fail-stop で検出されるが(urandom で確認)、黙って一致しないわけではない代わりに、セッションの復旧ができなくなる。
7. **再生のコスト**: 復旧時間は確定ターンの計算量の合計に比例する(解釈)。また各ターンは再生時にも同じ壁時計予算で切られるので、負荷の高い状況では再生自体がアボートしうる(未検証)。
8. **リソース**:
   - tmpfs(64 MiB×2)と `/dev/shm` はメモリを使う。cgroup なしの構成では、`/dev/shm` に書ける量を制限していない(未検証)。
   - FSIZE を超えると SIGXFSZ でゲストが落ちる。ドライバ本体に起きればセッションごと失われ、アボート+復旧になる。
   - OOM のとき systemd は scope を停止する。理由の区別には systemd のログか unit の Result が必要。
9. **systemd-run の依存**: ユーザーの systemd と D-Bus セッションが必要。ヘッドレスのサーバでは linger の設定などが要る可能性がある(未検証)。

## 未検証のもの

- seccomp の許可リスト方式、`--as-pid-1`、専用 uid の割り当て。
- スナップショットからの復旧。
- 複数スレッドが並行して effect を出す場合の journal の順序。
- ドライバで SIGXFSZ を無視したときの挙動。
- cgroup の `memory.events` を `--collect` なしで読む方法。
- ホストが Prism で行う受け入れ検査。今回は構文エラーの拒否(`Prism.parse(code).success?`)だけで、時間は測っていない。poc_invm の受け入れゲートは組み込んでいない。
