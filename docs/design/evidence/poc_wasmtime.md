# PoC: ruby.wasm を wasmtime（Node なし）でホストする — ツール呼び出し・永続セッション・メモリ上限・fuel

実施日: 2026-12-16。前回の調査（`poc_wasm.md`）の続き。前回は Node 上ではツール呼び出しが動いたが、wasmtime 上ではツールを呼ぶ経路がなかった（`require "js"` は JS ホストを前提にしているため）。

## 環境・入手物

| 物 | 版 / 出所 | 備考 |
|---|---|---|
| ruby.wasm | `ruby-4.0-wasm32-unknown-wasip1-full.tar.gz`（GitHub releases ruby/ruby.wasm **2.10.1**、sha256 `6c24914c…5d9766`） | 今回新たに `poc_wasmtime/downloads/rubywasm40full/` へ取得した。前回の minimal 版には `json` が無かった（`require "json"` → LoadError を確認）ため full 版を使う。stdlib の `.rb` は `/usr` を preopen して読ませる |
| wasmtime CLI | v48.0.11 x86_64-linux（前回取得物 `poc_wasm/downloads/wasmtime/` を再利用） | |
| wasmtime-py | 51.0.0（前回取得物 `poc_wasm/downloads/pywasmtime/`、pip `--target` 形式を再利用） | 指示にあった「スクラッチ内に venv を作る」はしていない。前回の取得物を再利用した |
| ホスト | Linux 6.14、24 コア、Python 3.12.3 | Python はすべて `-I` で実行した |

スクリプト: `<scratch>/poc_wasmtime/scripts/`。出力・ジャーナル: 同じ階層の `out/`。

| スクリプト | 内容 |
|---|---|
| `driver.rb` | ゲスト側の REPL ドライバ。JSON 行プロトコルで動く。トランスポートは `stdio` と `pio` の 2 種 |
| `wthost.py` | プロセス内ホスト（wasmtime-py）。Policy（許可リスト）、Journal（JSONL）、Session（ターン駆動・ターンごとの fuel・replay）を持つ |
| `g1_session.py` / `g1_cli.py` | 目標1。前者がプロセス内ホスト、後者が CLI をサブプロセスで動かすホスト |
| `g2_mem.py` / `g23_cli.py` | 目標2（と、CLI 版の目標3） |
| `g3_fuel.py` | 目標3（プロセス内ホスト。トラップ後の再入と journal replay による復元を試す） |
| `g4_startup.py` / `g4_cli.py` | 目標4（起動時間の内訳。キャッシュあり／なし／事前コンパイル） |
| `wasm_imports.py` | wasm モジュールの import/export 一覧を出す（目標1b/1c の根拠） |

### プロトコル（`driver.rb`）

- ホスト→ゲスト: `{"type":"eval","id":N,"code":…}`、`{"type":"tool_result","id":K,"ok":…,"value"|"error","denied":bool}`
- ゲスト→ホスト: `{"type":"ready"}`、`{"type":"tool_call","tool":…,"args":[…],"id":K}`、`{"type":"result","id":N,"ok":…,"value":inspect,"stdout":…}`
- ゲストは `SESSION = binding` を 1 つだけ持ち、毎ターンそこで `eval` する。これでローカル変数がターンをまたいで残る。
- スニペットの `$stdout` は StringIO に差し替えて捕捉する（プロトコルの行を壊さないため）。ツールは `tool(name, *args)` で呼び、`tool_result` を待ってブロックする。拒否された場合は `Harness::ToolDenied`、ツールの実行時エラーは `Harness::ToolError` を例外として上げる。

---

## 目標1: wasmtime 下でのツール呼び出し経路

### 1a. stdin/stdout を JSON 行の RPC 経路にする — **動く**

2 通りのホストで、端から端まで動いた。

**(i) CLI ホスト: wasmtime CLI をサブプロセスで起動し、Python ホストがパイプで駆動する**（`g1_cli.py`、トランスポート `stdio`）

- 実行コマンド: `wasmtime run --dir <full>/usr::/usr --dir scripts::/harness ruby --disable-gems /harness/driver.rb`
- 実際の出力（`out/g1cli_out.txt`、抜粋）:
  ```
  [turn 1] ok=True value=:defined                       # x = 41; def helper
  [turn 2] ok=True value=[42, 84]                       # x と helper がターンをまたいで残っている
  [turn 3] ok=True value=4 stdout='got: buy milk; write poc_wasmtime.md\n'   # ターンの途中でツールを呼び、結果を使って続行
  [turn 4] ok=True value=[42, "BUY MILK; WRITE POC_WASMTIME.MD", "buy"]     # ツール結果を入れた変数も残っている
  [turn 5] ok=True value="denied -> denied: tool 'shell' is not allowlisted"
  [turn 6] ok=True value="tool error -> KeyError: \"no such note: 'nope'\""
  [turn 7] ok=True value=0.0515                         # ゲスト内で測った 1 回あたりのツール往復時間 (ms)
  tool calls: 1003; host-side RTT median 0.029 ms p95 0.065 ms
  exit code after stdin close: 0
  ```

**(ii) プロセス内ホスト: wasmtime-py でターンを駆動する**（`g1_session.py` + `wthost.py`、トランスポート `pio`）

- 方式: Linker で WASI の import `fd_pread` / `fd_pwrite` だけを Python の関数に差し替える。ゲストは `STDIN.pread` / `STDOUT.pwrite` で通信する。ゲストが fd 0 を読んでブロックした瞬間がホストのコールバックになり、ここがターンの境目になる。ホストはここで次のスニペットを渡し、`Store.set_fuel(caller, …)` でターンごとの fuel を設定し直す。
- 先に試して**失敗した**方式: `fd_read` / `fd_write` を差し替え、fd 0/1 以外は元の WASI 実装（`Linker.get` で取り出したもの）に委譲する。stdlib の読み込み時に `trap: missing required memory export` で落ちた（実測）。ホストのコールバックから WASI 関数を呼ぶと、呼び出し元の wasm インスタンスが無いので memory を見つけられない、という原因だと解釈している。そのため、Ruby がほかの用途で使わない pread/pwrite を通信経路に転用した。
- 実際の出力（`out/g1_out.txt`、抜粋）:
  ```
  instantiate 2.0 ms
  [turn 1] ok=True value=:defined ... fuel_used=378373
  [turn 2] ok=True value=[42, 84] ... fuel_used=260990
  [turn 3] ok=True value=4 stdout='got: buy milk; write poc_wasmtime.md\n' latency=0.51ms fuel_used=823884
  [turn 4] ok=True value=[42, "BUY MILK; WRITE POC_WASMTIME.MD", "buy"]
  [turn 5] ok=True value="denied -> denied: tool 'shell' is not allowlisted"
  [turn 6] ok=True value="Harness::ToolError: KeyError: \"no such note: 'nope'\""
  [turn 7] ok=False error=Harness::ToolDenied: denied: tool 'write_file' is not allowlisted   # 捕捉されなかった拒否はそのターンの失敗になる
  [turn 8] ok=True value=42                             # ターンが失敗してもセッションは続いている
  [turn 9] ok=True value=0.1175 latency=117.70ms        # ゲスト内で測ったツール往復 0.1175 ms/回（1000 回）
  session end: exit(0)
  tool calls: 1004; host-side RTT median 0.087 ms p95 0.133 ms
  ```
- ジャーナル（`out/g1_journal.jsonl`、抜粋。noop の 1000 件は省略）:
  ```
  {"seq": 5, "kind": "eval", "turn": 3, "code": "note = tool(:read_note, 'todo')\n..."}
  {"seq": 6, "kind": "tool_call", "turn": 3, "tool": "read_note", "args": ["todo"], "decision": "allow", "result": "buy milk; write poc_wasmtime.md", "error": null}
  {"seq": 11, "kind": "tool_call", "turn": 5, "tool": "shell", "args": ["rm -rf /"], "decision": "deny", "result": null, "error": "denied: tool 'shell' is not allowlisted"}
  {"seq": 14, "kind": "tool_call", "turn": 6, "tool": "read_note", "args": ["nope"], "decision": "allow", "result": null, "error": "KeyError: \"no such note: 'nope'\""}
  {"seq": 17, "kind": "tool_call", "turn": 7, "tool": "write_file", "args": ["/etc/passwd", "x"], "decision": "deny", ...}
  ```

**判定: 動く（ただし注意点あり）**

注意点（解釈と未検証のものを含む）:
- プロトコルの完全性: スニペットは `STDOUT` 定数を直接使える。そのため偽の `tool_call` や `result` 行を書き込めるはずだが、**未検証**。偽装された行も、ツールに関してはホストの許可リストを通るので、能力の昇格にはならないと考えている（解釈）。一方でターンの区切りは偽装されうる。対策としては、ターンごとの nonce や、ホスト側での状態機械によるチェックが考えられる。
- pio 方式は、Ruby が `fd_pread` / `fd_pwrite` を stdlib 用途で使っていないことに依存している。今回の実行ではそれで問題なく動いた、というだけで、保証されているわけではない。
- CLI の `--dir` は読み取り専用にしていない。書き込みが可能かどうかは未検証。wasmtime-py 側は `preopen_dir(..., fs_mutable=False)` にした。
- Ruby の `Harness` モジュールはスニペットから書き換えられる。ただし権限の判断はすべてホスト側で行うので、守るべき境界はホストにある。

### 1b. カスタムのホスト import — **使えない（再ビルドが必要）**

`wasm_imports.py` で確かめた結果（`out/imports_out.txt`）:
- wasip1 の full 版（コマンド型）が import しているのは `wasi_snapshot_preview1` の 37 関数だけ。export は `memory`、`_start`、`wasi_vfs_*`、`asyncify_*`。独自の import 枠は無く、Ruby からホストの関数を直接呼ぶ手段は無い。追加するには C 拡張を入れて再ビルドする必要がある（今回はやっていない）。

### 1c. JS 以外のホスト向けの手段 — **試していない（候補のみ）**

- npm の `@ruby/4.0-wasm-wasi` に入っている `ruby+stdlib.wasm`（reactor 型）は、wit-bindgen の旧 canonical ABI で `rb-eval-string-protect`、`rb-funcallv-protect`、`ruby-init` などを export している。import は `rb-js-abi-host`（21 関数）、`canonical_abi`（3 関数）、WASI（35 関数）。`rb-js-abi-host` を wasmtime-py でスタブ実装すれば、ホストが export を呼んでターンを進める方式にできそうだが、**試していない**。
- full 版は wasi-vfs の export を持っている。stdlib を preopen する代わりにバイナリへ同梱（pack）できる可能性があるが、未検証。

---

## 目標2: メモリ上限 — **動く**（ゲストの中で NoMemoryError になり、セッションは続く）

条件: 上限 256 MiB（268435456 バイト）。スニペットは 2 つ。512 MiB の文字列を 1 つ作るものと、16 MiB ずつ確保し続けるもの。

**プロセス内ホスト、`Store.set_limits(memory_size=268435456)`**（`out/g2_out_268435456.txt`）:
```
host RSS after compile: VmRSS 1017780 kB (VmHWM 1943856)
[turn 1] ok=True  linear_mem=48MiB  host VmRSS 1050536
[turn 2] ok=False error=NoMemoryError: failed to allocate memory  linear_mem=48MiB host VmRSS 1050540   # 'a' * 512MiB
[turn 3] ok=True value=1000                                                                          # セッションは生きている
[turn 4] ok=True value="NoMemoryError: failed to allocate memory after 12 x 16MiB" linear_mem=241MiB host VmRSS 1247072
[turn 5] ok=True value=1000   linear_mem=241MiB
session end: exit(0)
```
**比較用: 上限なし**（`out/g2_out_none.txt`）:
```
[turn 2] ok=True value=536870912 latency=273.77ms linear_mem=817MiB host VmRSS 1844600
[turn 4] ok=True value="NoMemoryError: ... after 204 x 16MiB" linear_mem=4081MiB host VmRSS 5187144
```
**CLI ホスト、`-W max-memory-size=268435456`**（`out/g23cli_mem_out.txt`、子プロセスの RSS）:
```
ready: child VmRSS 96512 kB
[turn 2] ok=False error=NoMemoryError: failed to allocate memory   child VmRSS 96588
[turn 4] ... after 12 x 16MiB   child VmRSS 293156 (VmHWM 293156)
exit code 0
```

測定事実:
- 上限を設定すると、512 MiB の確保はゲスト内の `NoMemoryError` になった。トラップではない。ホストの RSS はほとんど増えなかった（+4 kB）。ゲストの線形メモリは 241 MiB で止まり、確保を続ける試みでもホストの RSS は約 +197 MB（プロセス内）で止まった。
- 上限なしでは、wasm32 の上限である約 4 GiB（4081 MiB）まで伸び、ホストの RSS は 5.19 GB になった。
- プロセス内ホストの RSS の基準値が約 1 GB と大きいのは、同じプロセスでモジュールをコンパイルしたためと考えられる（コンパイル中の VmHWM は 1.9 GB）。キャッシュや `.cwasm` から読み込んだ場合は、ロード直後で 24–86 MB だった（目標4）。

注意点:
- GC で解放しても線形メモリは縮まない（turn 5 で 241 MiB のまま）。wasm の仕様によるもの。
- 上限なしの場合、初期化直後の線形メモリは 304 MiB だった。上限ありでは 48 MiB だった。Ruby 側の初期確保が、grow に失敗すると小さい値に切り替えているように見えるが、原因は調べていない。

---

## 目標3: 同じドライバ内での fuel — **打ち切りは動く。トラップ後のセッションは失われる。journal replay で復元できる**

**プロセス内ホスト、ターンごとの fuel 1e9**（`out/g3_out.txt`）:
```
[turn 1] ok=True value=:ok fuel_used=669592                     # x = 1; note = tool(:read_note,'todo')
[turn 2] ok=True value=[2, "buy milk; write poc_wasmtime.md"] fuel_used=260959
session end: trap: ... wasm trap: all fuel consumed by WebAssembly after 187 ms   # turn 3: loop { i += 1 }
re-enter _start on the same instance: Trap ... wasm trap: wasm `unreachable` instruction executed
replay plan: 2 turns, 1 journaled tool results; skipped turn(s): [3]
[turn 1] ok=True value=:ok          (replay。read_note は再実行せず journal から返す。再実行されたら AssertionError を出すよう細工してある)
[turn 2] ok=True value=[2, "buy milk; write poc_wasmtime.md"]
[turn 3] ok=True value=[2, "buy milk; write poc_wasmtime.md", "nil"]   # x と note は復元された。暴走ターンの i は無い
restored session end: exit(0); wall incl. instantiate+boot+replay 130–132 ms
```
**CLI ホスト、`-W fuel=2000000000`**（セッション全体で 1 つの予算。`out/g23cli_fuel_out.txt`）:
```
[turn 1] ok=True  [turn 2] ok=True
[turn 3] INSTANCE DIED rc=134 trap=['2: wasm trap: all fuel consumed by WebAssembly'] after 77 ms
```

測定事実:
- 暴走ループは fuel を使い切ったところでトラップした。トラップするまでの時間は、プロセス内でターン予算 1e9 のとき約 182–187 ms、CLI で全体予算 2e9 のとき 77 ms（その前のターンで使った分を含む）。
- トラップしたあと、同じインスタンスに fuel を足して `_start` を呼び直すと `unreachable` でトラップした。インスタンスは再利用できない。CLI ではプロセスが終了コード 134 で終わった。
- 新しいインスタンスを作り、journal から「完了したターン」のコードを順に再実行し、ツール結果は journal から返すと、変数が戻った。インスタンス生成から replay 完了まで 130 ms（Ruby の起動 約 130 ms を含む）。

解釈と、設計への含意:
- fuel のトラップは「そのターンだけ失敗させる」仕組みではなく、「セッションごと失われる」仕組みである。セッションの状態を守るには、(a) journal replay（今回成功した）か、(b) スナップショットからの復元が必要になる。(b) は今回試していない。また、ネイティブのスタックがホストのコールバックの中にある状態では、線形メモリをコピーしてもその実行を再開することはできない（解釈）。
- replay で同じ状態に戻るのは、スニペットが決定的な場合だけである。時刻や乱数を使う場合は、前回の PoC で行った clock/random の固定と組み合わせる必要がある。ツールの副作用は journal から返すので、二重に実行されることはない（read_note で確認した）。
- プロセス内ホストなら、ターンの境目（pread のコールバック）で `Store.set_fuel` によりターンごとの予算を設定できる（実測で、1 ターンの使用量は 0.2M–0.8M fuel、ツール 1000 回で 3.5 億 fuel）。CLI の `-W fuel` はセッション全体で 1 つの予算になる。

---

## 目標4: 測定値（すべて実測。マシン 1 台、ほとんどが 1–4 回の実行）

### モジュールの読み込みと起動（プロセス内 wasmtime-py、fuel 有効、`out/g4_py_out.txt`）

| モード | load | instantiate | Ruby 起動から ready まで | ロード直後の RSS |
|---|---|---|---|---|
| キャッシュなし（`Module.from_file`） | 5461 / 5522 ms | 1.1 ms | 131 / 139 ms | 1.17–1.30 GB（VmHWM 2.2–2.5 GB） |
| `Config.cache` = スクラッチ内の toml、コールド | 5710 ms | 1.1 ms | 137 ms | 1.29 GB |
| 同上、ウォーム（3 回） | 151 / 150 / 416 ms | 1.1–2.0 ms | 131 / 137 / 344 ms | 86 MB |
| `Module.deserialize_file(.cwasm)`（64 MB） | 1 ms ×3 | 0.08–0.18 ms | 138–142 ms | 24 MB |

キャッシュディレクトリの大きさは 19 MB。ウォームの 3 回目（416 ms / 344 ms）は外れ値で、原因は調べていない。

### wasmtime CLI をサブプロセスで動かす場合（spawn から ready まで、`out/g4_cli_out.txt`）

| モード | spawn から ready まで |
|---|---|
| `-C cache=n` | 5357 / 4800 ms |
| `-C cache-config=<スクラッチ>`、コールド | 4833 ms |
| 同上、ウォーム | 245 / 237 / 416 ms |
| `wasmtime compile`（4713 ms）のあと `--allow-precompiled` で `.cwasm` を実行 | 141 / 136 / 138 ms |

なお、何も指定しない CLI は既定のキャッシュ `~/.cache/wasmtime` を使う。このディレクトリは前回の PoC で作られたもので、スクラッチの外にある。`-W fuel` を付けるとコンパイル結果が変わり、キャッシュに当たらない。1 回目の ready は 2547 ms、2 回目は 251 ms だった。

### ターンごとの遅延とツール往復時間

| 項目 | プロセス内（pio） | CLI＋パイプ（stdio） |
|---|---|---|
| 簡単なターンの遅延（eval を送ってから result が返るまで） | 0.11–0.51 ms | 0.05–1.3 ms |
| ツール往復時間（ゲスト内で測定、1000 回の平均） | 0.1027 / 0.1175 ms | 0.0515 ms |
| ツール往復時間（ホスト側、tool_result を送ってから次のゲスト行まで） | 中央値 0.081–0.087 ms、p95 0.096–0.133 ms | 中央値 0.029 ms、p95 0.065 ms |

解釈: プロセス内ホストのツール往復が CLI＋パイプより遅いのは、ctypes 経由の Python コールバック（iovec の読み書き）のコストが大きいためと考えられる。どちらの方式でも、LLM の 1 ターンにかかる時間と比べれば無視できる大きさである。

---

## まとめ（判定）

| 目標 | 判定 |
|---|---|
| 1a stdin/stdout の JSON 行 RPC | **動く**（CLI＋パイプ、wasmtime-py の pread/pwrite 差し替え、の両方。永続セッション、ターン途中のツール呼び出し、拒否、ジャーナルを実際に動かして確認した） |
| 1b カスタムのホスト import | **使えない**（配布されている wasip1 版の import は WASI のみ。再ビルドが必要） |
| 1c JS 以外のホスト向けの手段 | **試していない**（reactor 版の export を使う方式が候補） |
| 2 メモリ上限 | **動く**（ゲスト内で NoMemoryError、セッションは継続、ホストの RSS は上限内に収まる） |
| 3 fuel | **注意点つきで動く**（打ち切りはできるが、インスタンスは再利用不可。journal replay で復元できた） |
| 4 測定 | 実施した（上の表） |

測定していないこと: スナップショット（線形メモリの複製）からの復元、偽装したプロトコル行の挙動、CLI の `--dir` が書き込み可能かどうか、reactor 版をスタブ化して動かす方式。
