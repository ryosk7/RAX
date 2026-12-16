# ruby.wasm（CRuby 4.0、wasm32-wasip1）を CRuby ネイティブのホストから動かすランタイムの調査

調査日: 2026-12-16。gem のバージョンと日付は rubygems API（`/api/v1/versions/<gem>.json`）を同日に叩いて得た値。GitHub の値は `gh api` で同日に取得した。ソースを読んで確かめた項目と、実行して確かめた項目は分けて書く。**この調査では Ruby から何も実行していない。** wasmtime について「動いた」と書いている項目の根拠は、同じディレクトリの `poc_wasmtime.md`（wasmtime-py で実測したもの）である。

## Q1. CRuby 4.0 から使える、保守されている Ruby 埋め込み gem はあるか

### Takeaway
保守されていて CRuby 4.0 に対応した gem は **wasmtime（wasmtime-rb）だけ**である。wasmer gem は 2021 年から止まっている。Extism の Ruby SDK は 2024-07 から止まっている。WasmEdge・WAMR・wasm3 には Ruby バインディングが無い。kobako は wasm を使った別アプローチ（mruby ゲスト）で、活発に開発されている。

### Cited Findings
- **wasmtime（bytecodealliance/wasmtime-rb）**: 最新は 50.0.0（2026-10-28）。ネイティブ gem の `required_ruby_version` は `>= 3.3, < 4.1.dev` なので 4.0 を含む。直近のリリースは 49.0.3（2026-10-27）、48.0.2（2026-10-27）、47.0.3（2026-08-07）、46.0.0（2026-06-29）、45.0.0（2026-05-27）で、ほぼ毎月出ている。累計 560 バージョン、作者は "The Wasmtime Project Developers" — [rubygems API](https://rubygems.org/api/v1/versions/wasmtime.json)、[gem 情報](https://rubygems.org/api/v1/gems/wasmtime.json)
  - リポジトリ: archived ではない。最終 push は 2026-12-15、star 149。2026-12-15 に PR #699「Wasmtime 51.0.1」が出ていて、未マージ — [repo](https://github.com/bytecodealliance/wasmtime-rb)、[PRs](https://github.com/bytecodealliance/wasmtime-rb/pulls)
  - 50.0.0 gem は wasmtime を `=50.0.0` に固定している（feature `memory-protection-keys`）— [ext/Cargo.toml](https://github.com/bytecodealliance/wasmtime-rb/blob/main/ext/Cargo.toml)
- **wasmer（wasmerio/wasmer-ruby）**: 最新は 1.0.0（2021-07-01）で、全 6 バージョン。リポジトリは archived ではないが、最後の commit は 2023-10-26（「Allow bundler 2.0」）。README に書かれた対応 Ruby は 2.6／2.7／3.0 だけ — [rubygems API](https://rubygems.org/api/v1/versions/wasmer.json)、[repo](https://github.com/wasmerio/wasmer-ruby)
- **extism（extism/ruby-sdk）**: 最新は 1.0.1（2024-07-19）。リポジトリの最終 push は 2024-11-25、star 21。FFI で libextism を呼ぶ方式で（`lib/extism/libextism.rb` に `attach_function` が並ぶ）、libextism を別途インストールする必要がある。Extism 本体の最新は v1.42.0（2026-12-05）— [rubygems API](https://rubygems.org/api/v1/versions/extism.json)、[ruby-sdk](https://github.com/extism/ruby-sdk)、[libextism.rb](https://github.com/extism/ruby-sdk/blob/main/lib/extism/libextism.rb)、[extism releases](https://github.com/extism/extism/releases)
- **wasmedge gem**: 0.0.1（2021-05-13）だけがある。作者は "Wasmer Engineering"、説明は空、homepage は `github.com/wasmerio/wasmedge`。WasmEdge 公式のバインディングではない（名前を押さえておくための gem に見えるが、意図は確認していない）— [rubygems API](https://rubygems.org/api/v1/gems/wasmedge.json)
- **WAMR**: rubygems の `wamr` 0.1.0（2026-04-19）は無関係で、説明は「A quick tool to find projects that used Git」。GitHub で "wamr ruby" を検索しても該当するバインディングは無かった — [rubygems API](https://rubygems.org/api/v1/gems/wamr.json)
- **wasm3**: rubygems に該当する gem は無く（検索結果 0 件）、GitHub 検索でも Ruby バインディングは見つからなかった。wasm3 本体は README で「minimal maintenance phase」と宣言している。最終 push は 2026-09-30 — [wasm3 README](https://github.com/wasm3/wasm3)
- **wazero**（Go）: Ruby 向けの埋め込みは無い。最新は v1.12.0（2026-05-29）— [wazero releases](https://github.com/tetratelabs/wazero/releases)
- **kobako（elct9620/kobako）**: 「Embeddable Wasm sandbox for running untrusted mruby code from Ruby applications」。gem の最新は 0.35.0（2026-12-11）、Ruby `>= 3.3.0`。リポジトリ作成は 2026-05-13、最終 push は 2026-12-15。中身は独自の Rust ネイティブ拡張（`crates/kobako-wasmtime`）で、wasmtime を内部に組み込んでいる。wasmtime-rb gem には依存しておらず、gem の依存は msgpack と rb_sys だけ — [repo](https://github.com/elct9620/kobako)、[rubygems API](https://rubygems.org/api/v1/versions/kobako.json)

### Inferences
- 要件 1 を満たす候補は事実上 wasmtime-rb の一択である。ほかの wasm ランタイムを使うなら、自前で C 拡張を書くか、別プロセスのサイドカーにするしかない。

### Gaps
- wasmtime-rb の 50.0.0 ネイティブ gem を CRuby 4.0 に実際にインストールして試してはいない（gemspec の範囲で 4.0 を含むことは確認した）。
- 依頼にあった「Enclave」（mruby を埋め込むもの）は特定できなかった。

## Q2. wasip1 の ruby.wasm を動かせるか。WASI の import を個別に Ruby 関数へ差し替えられるか

### Takeaway
wasmtime-rb は wasip1 を持っており、`Linker#allow_shadowing=` と `func_new` もあるので、ソースを読む限り、wasmtime-py で作ったのと同じ fd_pread/fd_pwrite 差し替え方式は API の上で再現できる（**Ruby では未実行**）。Extism の Ruby SDK は WASI を on/off する bool しか持たず、WASI の import は差し替えられない。

### Cited Findings
- wasmtime-rb: `Wasmtime::WASI::P1.add_to_linker_sync(linker)` がある。`Store.new(engine, data, wasi_config:, wasi_p1_config:, limits:)` で WASI p1 のコンテキストを持たせる — [wasi.rs](https://github.com/bytecodealliance/wasmtime-rb/blob/main/ext/src/ruby_api/wasi.rs)、[store.rs](https://github.com/bytecodealliance/wasmtime-rb/blob/main/ext/src/ruby_api/store.rs)
- `Linker` には `allow_shadowing=`、`func_new`、`define`、`define_unknown_imports_as_traps`、`instantiate`、`use_deterministic_scheduling_functions` がある — [linker.rs](https://github.com/bytecodealliance/wasmtime-rb/blob/main/ext/src/ruby_api/linker.rs)
- `Caller` は `export`（ここから memory を取る）、`get_fuel`、`set_fuel`、`store_data` を持つ。そのためホスト関数の中で、ゲストのメモリを読み書きしたり、fuel を設定し直したりできる — [caller.rs](https://github.com/bytecodealliance/wasmtime-rb/blob/main/ext/src/ruby_api/caller.rs)
- `Memory` には `read`、`write`、`read_u32`、`write_u32`、`data_size`、`grow` などがある — [memory.rs](https://github.com/bytecodealliance/wasmtime-rb/blob/main/ext/src/ruby_api/memory.rs)
- WasiConfig は stdin を文字列やファイルにする設定、stdout/stderr をファイルや容量制限付きバッファにする設定、env、argv、ディレクトリのマップ、ネットワークの許可を持つ — [wasi_config.rs](https://github.com/bytecodealliance/wasmtime-rb/blob/main/ext/src/ruby_api/wasi_config.rs)
- 比較のため: wasmtime-py では、WASI の `fd_pread`／`fd_pwrite` だけを差し替えたツール往復が実際に動いた（ホスト側 RTT の中央値 0.087 ms）。ruby.wasm の full 版が import しているのは `wasi_snapshot_preview1` の 37 関数だけで、独自の import 枠は無い — `poc_wasmtime.md`（同じディレクトリ）
- Extism Ruby SDK: `Plugin.new(wasm, environment:, functions:, wasi: false, config:)` の形で、WASI は bool で on/off するだけ。ホスト関数は `HostEnvironment#register_import` で Extism 独自の名前空間に登録し、入出力は Extism kernel のメモリハンドル（`extism_current_plugin_memory_alloc` など）でやり取りする — [plugin.rb](https://github.com/extism/ruby-sdk/blob/main/lib/extism/plugin.rb)、[libextism.rb](https://github.com/extism/ruby-sdk/blob/main/lib/extism/libextism.rb)
- wazero（参考）: ModuleConfig で walltime、nanotime、乱数源を差し替えられる — [pkg.go.dev](https://pkg.go.dev/github.com/tetratelabs/wazero)

### Inferences
- wasmtime-rb では、`WASI::P1.add_to_linker_sync` を呼んだあと `allow_shadowing = true` にし、`func_new("wasi_snapshot_preview1", "fd_pread", …)` で上書きすれば、py 版と同じ構成になるはずである。Rust の `Linker` の shadowing の意味は py 版と同じ。ただし、これは実行して確かめていない。
- Extism は、ゲストが Extism PDK の ABI（入出力をハンドルで渡す）に従う前提で作られている。そのため、そのままの ruby.wasm（コマンド型、`_start`）とは噛み合わない。WASI の差し替え経路も無い。

### Gaps
- wasmtime-rb で shadowing した関数がホスト側の WASI 実装より優先されるかは、Ruby で実行して確かめていない。
- Extism の C API（`extism_plugin_new`）に ruby.wasm（27–64 MB、`_start` だけ）を渡してどう動くかは確かめていない。

## Q3. 決定的な実行計量（fuel）、呼び出しごとの予算、使い切ったあとの振る舞い

### Takeaway
wasmtime-rb は fuel（`Engine.new(consume_fuel: true)`、`Store#set_fuel`／`get_fuel`、`Caller#set_fuel`）と epoch 割り込みの両方を出しているので、ターンごとの予算を設定できる。fuel を使い切るとトラップが起き、そのインスタンスは再利用できない（py 版で実測。Ruby では未実行）。**ただし 2026-12-04 に公開された「fuel amplification」の脆弱性が、gem の 50.0.0 には未修正のまま残っている。**

### Cited Findings
- `Config` のキーに `consume_fuel`、`epoch_interruption`、`max_wasm_stack` がある。`Store` は `get_fuel`、`set_fuel`、`set_epoch_deadline` を持つ。`Engine` は `increment_epoch` を持ち、`start_epoch_interval` は tokio feature を有効にしたときだけ使える — [config.rs](https://github.com/bytecodealliance/wasmtime-rb/blob/main/ext/src/ruby_api/config.rs)、[store.rs](https://github.com/bytecodealliance/wasmtime-rb/blob/main/ext/src/ruby_api/store.rs)、[engine.rs](https://github.com/bytecodealliance/wasmtime-rb/blob/main/ext/src/ruby_api/engine.rs)
- py 版の実測: fuel を使い切ると「all fuel consumed」でトラップした。同じインスタンスで `_start` を呼び直すと `unreachable` でトラップした。そのため、セッションの状態は journal replay で復元した（インスタンス生成から復元完了まで 130 ms）。1 ターンの消費は 0.2M–0.8M fuel — `poc_wasmtime.md`
- GHSA-pv4f-cfmc-gph7（high、2026-12-04）: fuel を有効にしていても、Cranelift の LICM によって、消費した fuel に対して実行時間が超線形に増えることがある（悪意のあるモジュールは、少ない fuel で大量の計算ができる）。fuel が有効なときは LICM を無効にする形で修正された。修正版は 36.0.24、48.0.11、50.0.4、51.0.1 — [wasmtime advisories](https://github.com/bytecodealliance/wasmtime/security/advisories/GHSA-pv4f-cfmc-gph7)
- 2026-12-04 にはほかに「Lists of zero-sized types consume no hostcall fuel」（low、コンポーネントモデル）も公開されている — [wasmtime advisories](https://github.com/bytecodealliance/wasmtime/security/advisories)
- Extism Ruby SDK の FFI 定義には、fuel 関係の関数が無い（`extism_plugin_new` と `extism_plugin_cancel` だけ）。中断できるのは `cancel_handle` による外部キャンセルだけ — [libextism.rb](https://github.com/extism/ruby-sdk/blob/main/lib/extism/libextism.rb)
- wazero には fuel や命令数の計量が無い。中断は `WithCloseOnContextDone`（context のキャンセルや期限による）で行う — [pkg.go.dev](https://pkg.go.dev/github.com/tetratelabs/wazero)
- kobako は `timeout`（既定 60 s）と `cpu_timeout` を持つ。README には「kobako stops an infinite loop at most 12 ms after its timeout」とある。決定的な fuel 予算は README には書かれていない — [kobako README](https://github.com/elct9620/kobako)

### Inferences
- ゲストが LLM の生成したコードで、敵対的な入力になりうる場合、fuel の上限を信頼するには wasmtime 50.0.4 以降（wasmtime-rb なら 51.0.1 以降を使うリリース）が必要である。リリースされるまでは、epoch による壁時計の締め切りを併用するのが安全と考える。
- fuel のトラップはセッション全体を失わせる。そのためホストには journal replay か、スナップショットからの復元が必須である。

### Gaps
- wasmtime-rb 51.0.1 が rubygems に出る時期は不明（PR #699 は 2026-12-15 時点で open）。
- fuel を有効にした ruby.wasm の実行速度が、無効のときに比べてどれだけ落ちるかは測っていない。

## Q4. 線形メモリの上限

### Takeaway
wasmtime-rb は `Store.new(..., limits: {memory_size:, table_elements:, instances:, tables:, memories:})` を持つ。Extism Ruby SDK には、上限を設定する API がソースに見当たらない。

### Cited Findings
- `limits` オプション（`memory_size`、`table_elements`、`instances`、`tables`、`memories`）は `TrackingResourceLimiter` として Store に設定される — [store.rs](https://github.com/bytecodealliance/wasmtime-rb/blob/main/ext/src/ruby_api/store.rs)
- py 版の実測: `memory_size=256MiB` のとき、上限を超える確保はゲスト側で失敗した。ホストの RSS 基準値（約 1 GB）は、同じプロセスでモジュールをコンパイルしたことによるもので、`.cwasm` から読んだ場合は 24 MB だった — `poc_wasmtime.md`
- wazero は `WithMemoryLimitPages` を持つ — [pkg.go.dev](https://pkg.go.dev/github.com/tetratelabs/wazero)
- kobako は `memory_limit`（既定 4 MiB）を持つ — [kobako README](https://github.com/elct9620/kobako)
- Extism Ruby SDK の `manifest.rb` に、memory や timeout のフィールドは見つからなかった — [manifest.rb](https://github.com/extism/ruby-sdk/blob/main/lib/extism/manifest.rb)

### Gaps
- wasmtime-rb の `limits` を Ruby で試してはいない。

## Q5. 時刻と乱数の制御（決定性）

### Takeaway
wasmtime-rb には `WasiConfig#add_determinism` がある。これは `deterministic_wasi_ctx` を使って、時計を固定値にし、乱数を固定シードにする。細かい値が必要なら、Q2 の shadowing で `clock_time_get` や `random_get` を Ruby 関数に置き換えられるはずである（未実行）。

### Cited Findings
- `add_determinism`: 「Use deterministic implementations for clocks and random methods」。build のときに `check_determinism()` を通し、`deterministic_wasi_ctx::add_determinism_to_wasi_ctx_builder` を適用する。determinism を有効にした場合、ネットワークの設定は適用されない — [wasi_config.rs](https://github.com/bytecodealliance/wasmtime-rb/blob/main/ext/src/ruby_api/wasi_config.rs)
- `Linker#use_deterministic_scheduling_functions` もある（スケジューリング関数の決定的な実装。詳しい意味は読んでいない）— [linker.rs](https://github.com/bytecodealliance/wasmtime-rb/blob/main/ext/src/ruby_api/linker.rs)
- wazero の `WithRandSource` は「defaults to a deterministic source」— [pkg.go.dev](https://pkg.go.dev/github.com/tetratelabs/wazero)

### Gaps
- `add_determinism` が返す時刻の具体的な値（固定値なのか、呼ぶたびに進むのか）は確かめていない。

## Q6. スナップショットと復元、AOT コンパイル済みモジュールのキャッシュ

### Takeaway
AOT には対応している。`Engine#precompile_module`／`Module#serialize`／`Module.deserialize(_file)` がそろっていて、py 版では `.cwasm` の読み込みが 1 ms だった。インスタンスのスナップショット機能は組み込まれていない。`Memory#read`／`write` で線形メモリを丸ごと書き出し・書き戻しすることはできるが、mutable global（スタックポインタなど）や、ホストのコールバック中のネイティブスタックは保存できない。

### Cited Findings
- `Engine#precompile_module`、`#precompile_compatibility_key`、`Module.deserialize(engine, compiled)`、`Module.deserialize_file`、`Module#serialize` がある。deserialize には「同じ設定、同じ gem バージョン」が必要とドキュメントに書かれている — [module.rs](https://github.com/bytecodealliance/wasmtime-rb/blob/main/ext/src/ruby_api/module.rs)、[engine.rs](https://github.com/bytecodealliance/wasmtime-rb/blob/main/ext/src/ruby_api/engine.rs)
- wasmtime-rb の `Config` には、wasmtime-py の `Config.cache` に当たるディスクキャッシュのキーが見当たらない（config.rs を grep した範囲）— [config.rs](https://github.com/bytecodealliance/wasmtime-rb/blob/main/ext/src/ruby_api/config.rs)
- py 版の実測: コンパイルしない場合の load は約 5.5 s、`.cwasm`（64 MB）の deserialize は 1 ms。`-W fuel` を付けるとコンパイル結果が変わる（fuel の有無は `.cwasm` の互換性に影響する）— `poc_wasmtime.md`
- wazero は `NewCompilationCacheWithDir` でディスクキャッシュを持てる — [pkg.go.dev](https://pkg.go.dev/github.com/tetratelabs/wazero)

### Inferences
- `precompile_module` の結果をファイルに書き、`deserialize_file` で読めば、5 s のコンパイルは避けられる。キャッシュのキーには `precompile_compatibility_key` と、fuel／epoch の設定を含めるべきである。
- 状態の復元は、journal replay（py 版で動いた）を主にするのが現実的である。線形メモリのスナップショットは、ターンの境目、つまりゲストがホストのコールバックの中にいない場所でしか意味を持たない。ruby.wasm はコマンド型（`_start`）なので、そのような境目を作りにくい（推論）。

### Gaps
- wasmtime-rb の deserialize の時間は測っていない。

## Q7. セキュリティの実績と本番での利用

### Takeaway
wasmtime は advisory の公開が非常に活発で、2026 年だけでも critical のサンドボックス脱出系が複数ある（aarch64 や Cranelift の miscompile）。修正版は 36.x LTS、48.x、50.x、51.x の各系列に出ている。**ruby gem の 50.0.0 は wasmtime 50.0.0 に固定されているので、2026-12-04 に公開された critical 2 件と high 2 件の修正を含んでいない。** wasmtime-rb 自身にも advisory が 2 件ある。

### Cited Findings
- 2026-12-04 公開分: critical が「Cranelift: various jump offsets could overflow」（GHSA-wpp4-fx5c-2pjv）と「Cranelift spillslot offsets wrap for very large function frames」（GHSA-grwg-pjfq-cww7）。high が「Fuel amplification」（GHSA-pv4f-cfmc-gph7）と「bulk memory operations lack Spectre guards」（GHSA-2w65-gj86-pqc2）。いずれも 50.0.4 と 51.0.1 で修正されている — [wasmtime advisories](https://github.com/bytecodealliance/wasmtime/security/advisories)
- 2026-10-19: CVE-2026-115889（critical、Cranelift のビットパッキングによる miscompile）と CVE-2026-115893（critical、aarch64 の大きな `br_table`）— [wasmtime advisories](https://github.com/bytecodealliance/wasmtime/security/advisories)。二次ソースの報道: [The Hacker News](https://thehackernews.com/2026/10/two-critical-wasmtime-flaws-could-let.html)
- 2026-04-09: CVE-2026-34971（Cranelift の aarch64 miscompile によるサンドボックス脱出）と CVE-2026-34987（Winch、aarch64）— [Bytecode Alliance blog](https://bytecodealliance.org/articles/wasmtime-security-advisories)、[GitLab advisory](https://advisories.gitlab.com/cargo/wasmtime/CVE-2026-34971/)
- 2026-10-14: 「Filesystem sandbox escape when renaming symlinks with trailing slashes」（high、WASI の filesystem）。2026-11-19: Windows での WASI filesystem の脱出（high）— [wasmtime advisories](https://github.com/bytecodealliance/wasmtime/security/advisories)
- wasmtime-rb 自身の advisory（2026-10-27）: 「Data race in WASI when calling functions with `gvl: false`」と「Externref results may be stale references」— [wasmtime-rb advisories](https://github.com/bytecodealliance/wasmtime-rb/security/advisories)
- 本番での利用: wasmtime-rb の rubygems の累計ダウンロード数は 592,127。ruby_wasm gem（ruby.wasm のビルドツール）の 2.10.1 は 2026-08-01 に出ている — [rubygems API](https://rubygems.org/api/v1/gems/wasmtime.json)、[ruby_wasm versions](https://rubygems.org/api/v1/versions/ruby_wasm.json)

### Inferences
- advisory の数が多いのは、攻撃面の大きさ（Cranelift、コンポーネントモデル、wasi-http）と、公開の透明性の両方を表している。ruby.wasm のハーネスで使うのは「core module + wasip1」だけなので、コンポーネントモデル、wasi-http、GC 系の advisory の多くは関係しない。Cranelift の miscompile 系と WASI filesystem 系は関係する（推論）。
- 対策: wasmtime-rb が 51.0.1 をリリースするまで待つか、`ext/Cargo.toml` を 50.0.4 に上げて自前でビルドする。preopen は読み取り専用の最小限に絞る。`gvl: false` は使わない。

### Gaps
- wasmtime-rb を本番で使っている具体的な組織名は、一次ソースでは確かめていない。
- CVE-2026-115889 などの ID は桁の形式が普段と違う。GitHub advisory 上の記載と一致することは確認したが、NVD では照合していない。

## Q8. wasm を使わない代替案と、総合判定

### Takeaway
1 位は wasmtime-rb、2 位は「wasmtime CLI か wazero をサイドカーにする」。kobako は mruby 前提なので CRuby 4.0 の互換性という要件に合わない。別プロセスの CRuby を OS サンドボックスに入れる案は、互換性は最高だが、決定的な計量と決定性が無い。

### Cited Findings
- kobako: in-process の Wasm（wasmtime）＋ mruby ゲスト。Services（`bind`）、Mounts、egress 制御、`timeout`、`memory_limit` などの上限を持つ — [kobako README](https://github.com/elct9620/kobako)
- 別プロセスの CRuby を bubblewrap、seccomp、gVisor で囲み、DRb や JSON RPC でつなぐ案について、ここでは一次ソースによる比較評価をしていない（Gaps 参照）。

### Inferences（候補ごとの判定）
1. **wasmtime + wasmtime-rb — 採用を推奨（条件付き）**。要件 1–6 をすべて API で満たす: gem が保守されていて 4.0 に対応している。WASI p1 と shadowing がある。fuel、epoch、Caller#set_fuel がある。limits がある。add_determinism がある。precompile と deserialize がある。条件: (a) wasmtime 50.0.4 以降を含むリリースを使う（今の 50.0.0 には fuel amplification と critical の Cranelift バグが残っている）。(b) fd_pread の差し替えが Ruby でも動くことを PoC で確かめる。(c) スナップショットは journal replay で代替する。
2. **wasmtime CLI（または wazero）をサイドカーにする — 次点**。CLI の fuel はセッション全体で 1 つの予算になり、ターンごとには設定できない（py 版で実測）。wazero には fuel が無く、context による時間制限しかないが、時計、乱数、メモリ上限、コンパイルキャッシュは持つ。ホストとの往復は IPC になる。wasmtime-rb の修正版を待てない場合の代替。
3. **Extism + Ruby SDK — 不適**。SDK が 2024-07 から止まっている。fuel もメモリ上限も Ruby からは触れない。WASI の差し替えもできない。ゲストに PDK の ABI を求める。
4. **Wasmer + wasmer-ruby — 不適**。2021 年が最後で、Ruby 3.0 まで。メータリングは Rust のミドルウェアにしか無い。
5. **WasmEdge、WAMR、wasm3 — 不適**。Ruby バインディングが無い。wasm3 は最小保守モードで、64 MB のモジュールをインタプリタで動かすと遅い（推論、未測定）。
6. **kobako（mruby in wasm）— 目的が違うので不適**。ただし設計の参考になる（Services、Mounts、egress、上限の API の形）。CRuby 4.0 の stdlib や互換性が要るなら使えない。
7. **別プロセスの CRuby を OS サンドボックスに入れる — 補助案**。互換性は完全だが、決定的な計量が無く（rlimit や cgroup の CPU 時間だけ）、時刻と乱数を固定するのも難しい。スナップショットも無い。wasm 層の上にさらに多層防御として重ねる用途には使える（推論）。

### Gaps
- bubblewrap、seccomp、gVisor の個別の性能やセキュリティの実績はこの調査の範囲外で、出典付きの比較はしていない。
- 「Enclave」は特定できなかった。
