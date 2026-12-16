# CRuby の公開 Ruby API / C API によるエージェントハーネス機能の棚卸し(ハーネス機能から出発)

前提(依頼側で検証済み): credential・policy 判断・journal は、信頼できない LLM 生成コードと同じ VM には置けない(`Ruby::Box.main.eval` と `ObjectSpace` で抜けられ、TracePoint は無効化できる)。このメモは「小さな信頼コア(別プロセス or wasm ホスト)+ エージェント側 CRuby VM」という構成を前提とし、エージェント側 VM の中では各機構を **協調的(cooperative)な道具** として、つまり LLM が誤って踏み外さないためのガードレール・観測・UX として評価する。セキュリティ境界になるのはプロセス境界/wasm 境界と、ホストとゲストのオブジェクトプロトコルだけである。

証拠の凡例:
- 「local」= Ruby 4.0.7(`~/.local/share/rv/rubies/ruby-4.0.7/bin/ruby`)でこのセッション中に実行したチェック。スクリプトは `<scratch>/poc_invm/inventory/c1.rb`, `c2.rb`, `c3.rb`。
- 「4.1 NEWS」= ruby/ruby master の NEWS.md(「Ruby 4.1.0 で 4.0.0 以降に入った変更」を記載)。2026-12-16 に取得。リリース前なので変わる可能性がある。
- 「(not re-fetched)」= 既知の一次資料の URL を示しているが、このセッションでは取得し直していない事実。

---

## (1) コードの受け入れ: LLM が書いたスニペットの parse / validate / rewrite

### Takeaway
Prism は 4.0 で完全に使える状態にある(`Prism.parse`, パターンマッチ可能なノード, ローカル変数をスコープとして渡せる `scopes:`, `RubyVM::InstructionSequence.compile_prism`)。4.1 では `Ruby::Prism`(インタプリタ内蔵パーサ)と `Method#syntax_tree` / `Proc#syntax_tree` / `Thread::Backtrace::Location#syntax_tree` / `source_range` が加わる。ただしどちらも API が安定しない/experimental という扱い。parse → AST lint → rewrite → `compile_prism` → eval というパイプラインが標準機能だけで組める。

### Cited Findings
- 4.0.7 には `Prism::VERSION` "1.9.0" があり、`Prism.parse`, `parse_lex`, `parse_comments`, `parse_success?`, `parse_failure?`, `lex`, `dump`/`load`(シリアライズ), `parse_stream`, `scope`, `profile` が使える。4.0.7 には `Ruby::Prism` も `Method#syntax_tree` も無い — [local c1.rb]
- `Prism.parse("x + 1", scopes: [[:x]])` は `x` を `LocalVariableReadNode` として返し、`scopes:` を付けないと `CallNode` になる。既存の binding/REPL セッションの文脈でスニペットを正しく parse するのに必須 — [local c2.rb]
- 構文エラーは構造化された形で返る(`[:def_receiver, "expected a receiver for the method definition", line 1]`)。LLM に機械可読な修復フィードバックとして返せる — [local c2.rb]
- ノードは Ruby のパターンマッチが使える: `n in Prism::CallNode[name: :system | :exec | :spawn | :`]` は `system(...)` に true、`File.read` に false を返す — [local c2.rb]
- `RubyVM::InstructionSequence.compile_prism("1+2").eval` → 3。ISeq には `compile_prism`, `compile_parsey`, `compile_file_prism` もある — [local c1.rb/c2.rb]
- `RubyVM::AbstractSyntaxTree.of(proc)` は 4.0 で `RuntimeError: cannot get AST for ISEQ compiled by prism` を投げる。デフォルトの prism パーサでは、旧来の「実行中コードの AST 取得」経路は使えない — [local c2.rb]
- 4.1: 「`Ruby::Prism` is added as the parser built into the interpreter. Its API may change between minor versions (Feature #22379)」。`prism` gem はバンドル gem になる(Bundler 利用時は Gemfile への記載が必要)。prism 2.3.0 — [4.1 NEWS](https://github.com/ruby/ruby/blob/master/NEWS.md)
- 4.1: `Method#syntax_tree`, `UnboundMethod#syntax_tree`, `Proc#syntax_tree`, `Thread::Backtrace::Location#syntax_tree`(Feature #21795)と、それらの `source_range`(#21998, #22212) — [4.1 NEWS](https://github.com/ruby/ruby/blob/master/NEWS.md)
- `#syntax_tree` は `Prism::Node`(例: `Prism::DefNode`)を返す。仕組みは、parse 時に ISeq に保存したソースハッシュで検証しつつ、ソースを parse し直して `node_id` で引くもの。そのためファイルが読めることが前提で、確実に取れないとき(eval されたコードなど)は `nil` を返す。prism のバージョンをまたぐと `node_id` が不安定で、ブロック由来の proc は `BlockNode` ではなく外側の `CallNode` を返す。`TracePoint#syntax_tree` は実装されていない。matz はこれを experimental として承認した — [Feature #21795](https://bugs.ruby-lang.org/issues/21795)
- `TracePoint :script_compiled` は eval されたソース文字列(`eval`, `Kernel.eval`, `binding.eval`, `instance_eval`)とその ISeq を受け取るが、`RubyVM::InstructionSequence.compile("4")` では発火しなかった — [local c2.rb]
- `Exception#detailed_message(highlight: false)` は error_highlight のキャレット付きスニペットを返す(`nil.foo` の `^^^^`)。そのまま LLM 向けのエラーテキストになる — [local c2.rb]

### Inferences
- 受け入れパイプライン(エージェント VM 側、協調的に使う): `Prism.parse(src, scopes: [binding.local_variables])` → エラーなら構造化診断を LLM に返す → `Prism::Visitor`/パターンマッチによる lint(禁止 API の呼び出し、`ObjectSpace`, `Ruby::Box`, `TracePoint`, `binding`, `instance_variable_get`, `const_get` 等への警告)→ 必要なら rewrite(Prism の位置情報を使ってソース片を置換)→ `compile_prism(src, file, path, line)` に疑似ファイル名(例 `turn-12/snippet-3.rb`)を付けて eval する。疑似ファイル名は以降の backtrace・Coverage・allocation trace 全部の結合キーになる。
- この lint はセキュリティではない(メタプログラミングで回避できる)。目的は誤操作の削減と、ホストに送る「意図」の要約である。
- 4.1 の `Method#syntax_tree` は「スキルのソースを取り戻して LLM に見せる」用途に効く。ただし eval で生成したスキルは nil になりうるので、スキルはファイルに書き出してから `require`/`load` するほうが、`syntax_tree`・`source_location`・ISeq キャッシュの全部に有利。

### Gaps
- `Ruby::Prism` と `Prism` gem の API 差分は 4.1 リリース版で確認していない(4.1 ビルドが手元に無い)。
- Prism の rewrite 支援 API(`Prism::Translation`, 位置ベースの書き換えヘルパ)は網羅調査していない。

---

## (2) 作用(effect)の捕捉と、承認・予算のための中断

### Takeaway
エージェント VM 内では、Fiber が「承認待ちで止めて、後で値を入れて再開する」ための自然な継続になる。`Fiber::Scheduler` は I/O・sleep・timeout・DNS・プロセス待ちなど **ブロッキング操作のフック** であって、全作用のフックではない。実際の作用(ファイル・ネットワーク・プロセス)はホスト側 capability の RPC としてだけ提供し、ゲストからの呼び出しを Fiber で中断するのが筋がよい。

### Cited Findings
- `Fiber::Scheduler` は定数としては存在しない(インターフェース仕様のみ)。`Fiber.set_scheduler`, `Fiber.schedule`, `Fiber.scheduler`, `Fiber.current_scheduler`, `Fiber.blocking`, `Fiber.blocking?`, `Fiber[]`/`Fiber[]=` がある — [local c1.rb]
- 必須フックは `block`, `unblock`, `kernel_sleep`, `io_wait`, `fiber_interrupt`。任意フックは `io_read`, `io_write`, `io_pread`, `io_pwrite`, `io_select`, `io_close`, `process_wait`, `timeout_after`, `address_resolve`, `blocking_operation_wait`, `yield`。`fiber` は推奨(`Fiber.schedule` はこれに委譲する) — [Fiber::Scheduler docs (master)](https://docs.ruby-lang.org/en/master/Fiber/Scheduler.html)
- 4.1: 「The `fiber_interrupt` hook is now required」(GH-18513)。IO::Buffer 系フックは experimental でなくなった(GH-18483) — [4.1 NEWS](https://github.com/ruby/ruby/blob/master/NEWS.md)
- Fiber storage: `Fiber[:budget]=10` は子 Fiber に継承され、`Fiber.new(storage: {budget: 1})` で上書きできる。ターン単位の予算や trace id の伝播に使える — [local c2.rb]
- `Thread.handle_interrupt(RuntimeError => :never){...}` の中では `Thread#raise` が遅延され、ブロックを抜けた時点で届く(`[:critical_done, [:rescued, "budget"]]`)。予算超過の割り込みで journal 送信などのクリティカル区間を壊さない — [local c3.rb]
- 4.1: 新しい Ractor は、作成元スレッドの fiber storage と `Thread.handle_interrupt` の状態を引き継がなくなる(GH-17639, GH-17640) — [4.1 NEWS](https://github.com/ruby/ruby/blob/master/NEWS.md)
- 4.1: `Ractor::Port#receive`, `Ractor.receive`, `Ractor.select` に `timeout:` が付く(`timeout: 0` はブロックしない)(Feature #22255) — [4.1 NEWS](https://github.com/ruby/ruby/blob/master/NEWS.md)

### Inferences
- 推奨構成: ゲストが呼ぶ capability メソッド(例 `fs.write(path, data)`)は、要求を Data 値にしてホストへ送り、`Fiber.yield` で止まる。ホストが承認したら返信で resume、拒否なら例外を resume 先に投げる。LLM のコードからは同期呼び出しに見える(Python の asyncio や JS の await と違い、色付き関数(colored function)にならない)。これは CRuby の Fiber が持つ明確な利点。
- `Fiber::Scheduler` の主な用途は (a) ゲスト内に残る標準ライブラリの I/O(`sleep`, `Timeout.timeout`, `IO` の wait)をホストのイベントループと協調させること、(b) `kernel_sleep`/`timeout_after` を仮想時間にして実行を決定的にすること(replay に効く)。`File.read` などの通常ファイル I/O や `system` を全部捕捉できる保証は無いので、作用の遮断はホスト側でやるべき。
- Ractor ポートの `timeout:`(4.1)は、ホスト応答待ちのデッドライン実装をそのまま提供する。

### Gaps
- Fiber::Scheduler の各フックが実際にどの操作で発火するか(`File.read`, `system`, バッククォート, `getaddrinfo`)を検証しようとしたが、自作の最小スケジューラが `SystemStackError` で落ち、結論は出ていない(私の実装ミスの可能性が高い)。メイン PoC 側での確認が必要。
- ドキュメントの「インターセプトされない操作」の節は、取得した範囲(先頭 100k 文字)に見当たらなかった。

---

## (3) capability のスコープ付けと最小権限(協調的に使う)

### Takeaway
refinements は `send`/`public_send`/`method`/`respond_to?`/`&method(...)`/`bind_call` まで、`using` の字句スコープ内で効く。そのため「このスキルファイルの中だけ `Fs#read` の意味を変える」といった **字句スコープの API 方言** を作れる。ただし `using` していないコードは本物を呼べる。BasicObject proxy と Data(frozen)は capability オブジェクトの形として素直に使えるが、どれも同一 VM 内では境界にならない。

### Cited Findings
- `using Cap` スコープ内では、direct / `send` / `public_send` / `method(:read).call` / `respond_to?` / `map(&f.method(:read))` / `Fs.instance_method(:read).bind_call` がすべて refined 版を呼んだ。スコープ外の `Fs.new.read` は本物を呼ぶ — [local c2.rb]
- `Module#refinements`, `Refinement#target`, `Module.used_refinements` が存在する(どの方言が有効かを内省できる)。`Ruby::Box.used_refinements`/`used_modules` もある — [local c1.rb]
- `BasicObject` ベースの `method_missing` proxy: 許可したメソッド(`read`)は転送し、`write` は "denied write"、`instance_variable_get` は `NoMethodError`(BasicObject には無いため)— [local c3.rb]
- 同一 VM 内では `ObjectSpace.each_object(Class)` から `File` そのものが見つかる(`count == 1`)。proxy で隠しても実体に到達できる — [local c3.rb]
- `Data.define` のインスタンスは `frozen? == true` だが、`Ractor.shareable?` は false(中身の String が frozen でないため)。`Ractor.make_shareable` 後は true になる。`Data#with` で非破壊更新できる — [local c2.rb]
- `Ractor.make_shareable(h)` は深く freeze する(`[true, true, true]`)— [local c3.rb]
- singleton class で `undef_method` すると `respond_to?` は false になる — [local c3.rb]
- `Module#set_temporary_name("skill:fetch_issue")` で匿名クラスに表示名を付けられる(backtrace や inspect に出る)— [local c2.rb]

### Inferences
- capability = ホストが発行した不透明なハンドル(ID)+ ゲスト側の薄い BasicObject proxy。proxy のメソッド呼び出しは全部メッセージになる。ゲスト側の refinements・proxy・freeze は「LLM が正しい API を使いやすくする」ための型付きの面(surface)。認可はホストが ID ごとに行う。
- refinements の字句スコープ性は面白い性質で、スキルファイルごとに `using Harness::Dialect::ReadOnly` と宣言させれば、そのファイル内の `File.write` を「承認付き write」に差し替えられる(協調的なデフォルト)。evaluator 側の `eval` には、文字列先頭の `using` が効く(main の `using` は file/eval トップレベルで有効)。
- `Module#prepend` / singleton class によるメソッドの包み込みは観測(ログ)に向いている。同一 VM 内では `Module#instance_method` を事前に取得されていたり `UnboundMethod#bind_call` を使われたりすると回避されるので、制限には向かない。

### Gaps
- refinements が `Kernel#send` を経由した `define_method`・`Symbol#to_proc`(`&:read`)でどう振る舞うかは、`&method` 以外は確認していない。
- refinements の `instance_eval`/`class_eval` 文字列内での扱いは未確認。

---

## (4) 予算と計測(metering)

### Takeaway
単調増加カウンタ(`GC.stat(:total_allocated_objects)`、`GC.stat(:time)`、TracePoint の event カウント、Coverage)がターン単位の計測に使える。`ObjectSpace.count_objects` は GC で減るので差分の予算には使えない。CPU 時間と wall time の強制はホスト(プロセス rlimit、wasm fuel/epoch)でやり、ゲスト内では `Thread#raise` + `handle_interrupt` による協調的な打ち切りにとどめる。

### Cited Findings
- `GC.stat` のキーには `count, time, marking_time, sweeping_time, total_allocated_objects, total_freed_objects, malloc_increase_bytes, minor_gc_count, major_gc_count, heap_live_slots, old_objects, …` がある — [local c1.rb]
- 1000 個の String を作る前後で、`GC.stat(:total_allocated_objects)` の差分は +1994、`ObjectSpace.count_objects[:T_STRING]` の差分は -1491(途中で GC が走った)— [local c3.rb]
- `RubyVM.stat` は `constant_cache_invalidations`, `constant_cache_misses`, `global_cvar_state`, `next_shape_id`, `shape_cache_size` を返す(メタプログラミングの「荒さ」の指標になる)— [local c3.rb]
- `GC.config` → `{rgengc_allow_full_mark: true, implementation: "default"}`。`GC.measure_total_time`, `GC.total_time` がある — [local c1.rb]
- 4.1: `GC.stat` に `process:` オプション。新しいキーとして `:total_malloc_bytes`, `:total_free_bytes`, `:global_gc_count` など。`:heap_allocatable_slots` は `:heap_allocatable_bytes` に置き換え。`GC.start(global: false)` による Ractor ローカル GC。per-Ractor GC(Feature #22227)— [4.1 NEWS](https://github.com/ruby/ruby/blob/master/NEWS.md)
- TracePoint: `TracePoint.new/trace/stat/allow_reentry`。インスタンスメソッドは `enable/disable/enabled?/binding/callee_id/defined_class/eval_script/event/instruction_sequence/lineno/method_id/parameters/path/raised_exception/return_value/self` — [local c1.rb]
- `tp.enable(target: method(:m1))` で特定メソッドにだけ有効化でき、その呼び出し数を数えられた(2)— [local c2.rb]
- イベントビット: `LINE, CLASS, END, CALL, RETURN, C_CALL, C_RETURN, RAISE, B_CALL, B_RETURN, THREAD_BEGIN, THREAD_END, FIBER_SWITCH, SCRIPT_COMPILED, RESCUE`。内部イベントは `SWITCH, NEWOBJ, FREEOBJ, GC_START, GC_END_MARK, GC_END_SWEEP, GC_ENTER, GC_EXIT` — [include/ruby/internal/event.h (4.0.7 ローカルヘッダ)](https://github.com/ruby/ruby/blob/master/include/ruby/internal/event.h)
- 内部イベントは C からしか登録できない。「in internal events, you can not use any Ruby APIs (even object creations). This is why we can't specify internal events by TracePoint directly. Limitations are MRI version specific.」— [include/ruby/debug.h](https://github.com/ruby/ruby/blob/master/include/ruby/debug.h)
- 内部イベントのフックの中ではオブジェクトを作れないので、後処理は `rb_postponed_job_preregister` / `rb_postponed_job_trigger` で遅延させる設計になっている(`rb_postponed_job_register` は deprecated で、register_one 相当の意味に変わった)— [include/ruby/debug.h](https://github.com/ruby/ruby/blob/master/include/ruby/debug.h)
- `Coverage.setup(lines: true, eval: true)` + `resume`/`suspend` で、eval したスニペット(疑似ファイル名 `snippet.rb`)の行カバレッジ `{lines: [1, 1]}` が取れる — [local c2.rb]
- `Thread#raise` + `Thread.handle_interrupt` については (2) を参照 — [local c3.rb]

### Inferences
- ゲスト内メータの候補: 各ターンの開始と終了で `GC.stat` を差分(alloc 数、GC 時間)、`TracePoint(:call, :c_call)` の件数(重いので、サンプリングするか `target:` で絞る)、`Coverage.peek_result` で「どのスキルの何行が実行されたか」を取ってコンテキスト要約に使う。
- `:line` イベントで命令数を近似する fuel 方式は、ゲスト内では無効化されうるので信頼しない。強制力のある fuel は wasm ホスト(wasmtime fuel/epoch interruption)で持つ。
- NEWOBJ/FREEOBJ の C フックは、ネイティブ拡張を入れられるならアロケーション予算を厳密に数えられる。ただしフック内の制約は厳しい(Ruby API 不可)。

### Gaps
- TracePoint の各イベントのオーバーヘッドは計測していない。
- `Timeout.timeout` の 4.0 での実装(timeout スレッド 1 本)の詳細は確認していない。

---

## (5) LLM コンテキストのための world-state ビュー

### Takeaway
`ObjectSpace.dump`(JSON)、`reachable_objects_from`、allocation trace(ファイル/行)、`memsize_of`、`Binding#local_variables`、`detailed_message`、`pretty_inspect`/`inspect` の上書きを組み合わせると、「LLM に今見せるべきヒープの要約」を作れる。疑似ファイル名つきで eval しておけば、オブジェクトを「どのターンのどのスニペットが作ったか」で帰属できる。

### Cited Findings
- `ObjectSpace.dump({a: "secret"})` → `{"address":..., "type":"HASH", "shape_id":0, "slot_size":160, "class":..., "size":1, "references":[...], "memsize":160, "flags":{...}}`。値そのものは含まれない(参照アドレスのみ)。`dump_all`, `dump_shapes` もある — [local c3.rb/c1.rb]
- `ObjectSpace.reachable_objects_from(["x", :y, {k: 1}])` → `[Array, "x", {k: 1}]`(クラスと子オブジェクト。シンボルの即値は出ない)— [local c3.rb]
- `ObjectSpace.trace_object_allocations{ Object.new }` の中で `allocation_sourcefile`/`allocation_sourceline` が取れる(`["c3.rb", 23]`)。他に `allocation_class_path`, `allocation_method_id`, `allocation_generation` がある — [local c3.rb/c1.rb]
- `Binding#local_variables`, `local_variable_get/set/defined?`, `receiver`, `source_location`, `implicit_parameters`(`it`/`_1` 系。4.0 で新規)— [local c1.rb/c2.rb]
- 4.1: `ObjectSpace._id2ref` と `ObjectSpace.count_nodes` が削除される。Ractor 下では `ObjectSpace.each_object` が呼び出し元 Ractor のオブジェクトと共有可能オブジェクトだけを返す — [4.1 NEWS](https://github.com/ruby/ruby/blob/master/NEWS.md)
- `ObjectSpace::WeakMap` と `ObjectSpace::WeakKeyMap` がある — [local c1.rb]

### Inferences
- 「ワークスペース」= エージェントのトップレベル binding。各ターンの後に `local_variables` を走査し、各値について `inspect`(長さ制限つき)・クラス・`memsize_of`・allocation 位置(ターン/スニペット)を JSON 化して LLM に返す。大きな値は `ObjectSpace.dump` 風の要約にする。
- ドメインオブジェクトに `inspect`/`pretty_print` を定義するのは、LLM 向け表示を設計するための正規の拡張点。秘密値は、そもそもゲストに存在しない(ホストに置く)ので、マスキングの心配が小さくなる。
- `WeakKeyMap` は「オブジェクト → メタデータ(どのターンで作られたか、承認状態)」を GC を妨げずに付けるのに適する。

### Gaps
- `dump_all` の出力サイズと所要時間は計測していない。
- 4.1 の per-Ractor GC で `dump_all` の対象範囲がどう変わるかは未確認。

---

## (6) 実行の内省(introspection)

### Takeaway
`caller_locations`/`Thread::Backtrace::Location`(4.1 では `syntax_tree`/`source_range` が付く)、`Thread.each_caller_location`、`Kernel#binding`、TracePoint の `binding`/`parameters`/`return_value` は Ruby から、`rb_debug_inspector_open`(任意フレームの self/class/binding/iseq/depth)と `rb_profile_frames`(GVL 下での軽量サンプリング)は C から使える。

### Cited Findings
- `caller_locations(0,1).first` → `path "c2.rb", lineno 48, label "Object#zz", base_label "zz"` — [local c2.rb]
- `Thread.each_caller_location` がある — [local c1.rb]
- C API: `rb_debug_inspector_open(func, data)`。コールバック内で `rb_debug_inspector_backtrace_locations`, `_frame_self_get`, `_frame_class_get`, `_frame_binding_get`, `_frame_iseq_get`, `_frame_depth`, `rb_debug_inspector_current_depth` を使える。「Inspection shall happen only inside of them. The passed pointers gets invalidated once after the callback returns.」— [include/ruby/debug.h](https://github.com/ruby/ruby/blob/master/include/ruby/debug.h)
- C API: `rb_profile_frames`, `rb_profile_thread_frames`, `rb_profile_frame_{path,absolute_path,label,base_label,full_label,first_lineno,classpath,singleton_method_p,method_name,qualified_method_name}` — [include/ruby/debug.h](https://github.com/ruby/ruby/blob/master/include/ruby/debug.h)
- C API: `rb_add_event_hook2`, `rb_thread_add_event_hook(2)`(スレッド単位)、`rb_tracepoint_new`, `rb_tracearg_*`(`binding`, `self`, `return_value`, `raised_exception`, `eval_script`, `instruction_sequence`, `object`)— [include/ruby/debug.h](https://github.com/ruby/ruby/blob/master/include/ruby/debug.h)
- 4.1: `Thread::Backtrace::Location#syntax_tree` と `#source_range` — [4.1 NEWS](https://github.com/ruby/ruby/blob/master/NEWS.md)
- `RubyVM::AbstractSyntaxTree.node_id_for_backtrace_location` が存在する — [local c1.rb]

### Inferences
- 失敗時の LLM 向けレポート: 例外 → `backtrace_locations` をスニペット疑似ファイルに限定 → 4.1 なら `Location#syntax_tree` で失敗したノードそのもの、4.0 なら `detailed_message`(error_highlight)→ 失敗フレームの binding のローカル変数要約(Ruby 側の `TracePoint(:raise)` の `tp.binding`。C 側なら debug inspector)。binding_of_caller 系 gem は `rb_debug_inspector_open` の上に作られているもので、同じことを TracePoint(:raise) である程度代替できる。
- `rb_profile_frames` によるサンプリングで「LLM のコードがどこで時間を使っているか」を低コストに取れる(stackprof 等と同じ基盤)。

### Gaps
- binding_of_caller gem の 4.0 対応状況は確認していない。
- `rb_debug_inspector_open` を 4.0.7 で実際にビルドして使う確認はしていない(ヘッダの宣言だけを確認)。

---

## (7) 永続化と checkpoint の補助

### Takeaway
CRuby は VM 全体の checkpoint(プロセス状態のスナップショット)を提供しない。現実的なのは (a) ワークスペース変数を `Marshal`(`marshal_dump`/`marshal_load` で外部資源を「再接続必要」に落とす)で保存すること、(b) スキルを ISeq バイナリでキャッシュすること、(c) ターンのソース列(journal)の再実行で復元すること、の組み合わせ。Proc/Binding/Thread/Fiber は Marshal できない。

### Cited Findings
- `Marshal.dump(proc{})` → `TypeError: no _dump_data is defined for class Proc` — [local c2.rb]
- `Data` インスタンスは Marshal で往復できる — [local c2.rb]
- `marshal_dump` で `@sock` を捨て、`marshal_load` で `:reconnect_needed` を設定できる(`[[:@url, "x"], [:@sock, :reconnect_needed]]`)— [local c3.rb]
- `RubyVM::InstructionSequence#to_binary("meta")` → 332 バイト、`load_from_binary(bin).eval` → 42。`load_from_binary_extra_data(bin)` → `"meta"`(メタデータの埋め込みに使える)— [local c2.rb]
- 壊れたバイナリでは `RuntimeError: broken binary format` — [local c3.rb]
- 4.1: `RubyVM::InstructionSequence.load_from_binary` が任意の `file`/`path` 引数を受け付ける(#17593, #22395)。C API `rb_iseq_load_from_binary`(#22222)— [4.1 NEWS](https://github.com/ruby/ruby/blob/master/NEWS.md)
- ISeq は MRI 固有で、バイナリ形式は Ruby のバージョン/プラットフォーム間で互換が無い旨がドキュメントにある — [RubyVM::InstructionSequence docs](https://docs.ruby-lang.org/en/4.0/RubyVM/InstructionSequence.html)(not re-fetched)

### Inferences
- スキルキャッシュ: 承認済みスキルのソースのハッシュ + `RUBY_VERSION`/`RUBY_PLATFORM` + prism バージョンをキーにして ISeq バイナリを保存する。`extra_data` に承認 ID を入れる。`load_from_binary` は検証せずにロードするので、バイナリは信頼コアが署名/保管したものだけを渡す。バイナリはゲスト内で作ってホストに保存させるのではなく、ホストがソースを保存し、ゲストがコンパイルし直すほうが安全(キャッシュは速度のための最適化にとどめる)。
- checkpoint の本命はイベントソーシングで、ホストの journal(各ターンのソース + 作用の結果)を、作用だけをリプレイ値で差し替えて再実行する。決定性のために `Fiber::Scheduler` の `kernel_sleep`/`timeout_after`、`Random::DEFAULT` の seed、`Time.now` の差し替え(refinement か prepend)が補助になる。
- `ObjectSpace.dump_all` は値を含まないので、復元用スナップショットにはならない(診断用)。

### Gaps
- wasm 側で線形メモリごとスナップショットする方法(Wizer など)は、このメモの範囲外として調べていない。

---

## (8) スキル/capability の衛生(hygiene)

### Takeaway
`Ruby::Box`(4.0、experimental、`RUBY_BOX=1` 必須)は、スキルごとに monkey patch・グローバル変数・トップレベル定数・ロード済みファイルを分ける **衛生機構** として使える。セキュリティ境界ではない(ドキュメントも何も保証していない。依頼側の実験で escape を確認済み)。`autoload`、`Module#set_temporary_name`、`const_source_location` と組み合わせて、スキルを遅延ロードし、名前を付け、出所を辿れるようにする。

### Cited Findings
- 4.0.7 で `RUBY_BOX=1` のとき、インスタンスメソッドは `eval, inspect, load, load_path, main?, master?, require, require_relative, root?`、特異メソッドは `constants, current, enabled?, main, master, nesting, root, used_modules, used_refinements`。起動時に experimental 警告が出る — [local]
- Box が分けるもの: そのボックスでロードしたファイル、そのボックス内で定義した定数/クラス、組み込みクラスへの monkey patch、組み込みクラスのクラスインスタンス変数/クラス変数/定数、グローバル変数、トップレベル定数・メソッド、RubyGems/ErrorHighlight/DidYouMean/SyntaxSuggest。「Ruby Box works in file scope. One .rb file runs in a single box.」— [Ruby::Box docs 4.0](https://docs.ruby-lang.org/en/4.0/Ruby/Box.html)
- 分けないもの: 組み込みクラスの同一性(`box::String == String`)、`$LOAD_PATH`/`$LOADED_FEATURES` はロードした側のボックスで決まる、組み込みメソッドは root ボックスで動く、ボックス内のトップレベルメソッドを外に公開する手段は無い — [Ruby::Box docs 4.0](https://docs.ruby-lang.org/en/4.0/Ruby/Box.html)
- 既知の問題: `RUBY_BOX=1` でネイティブ拡張のインストールが失敗しうる。`active_support/core_ext` が失敗しうる。「Defined methods in a box may not be referred by built-in methods written in Ruby」。TODO として、ボックスごとの `TOPLEVEL_BINDING`、`warn` がボックスの `$VERBOSE`/`Warning.warn` を尊重すること、が挙がっている。セキュリティに関する記述は無い — [Ruby::Box docs 4.0](https://docs.ruby-lang.org/en/4.0/Ruby/Box.html)
- 4.1 NEWS には Ruby::Box の記載が無い(取得時点)— [4.1 NEWS](https://github.com/ruby/ruby/blob/master/NEWS.md)
- `Warning.warn` を prepend でフックすると、カテゴリ付きで警告を取れる(`[[:deprecated, "hello\n"]]`)。カテゴリは `deprecated, experimental, performance, strict_unused_block` — [local c2.rb/c1.rb]

### Inferences
- 使い方: スキル 1 つ = ファイル 1 つ = `Ruby::Box` 1 つ。ハーネスはボックスごとに `box.require(skill_path)` し、公開 API は `box::SkillName` 経由で取る。LLM が試行錯誤で `String` に monkey patch しても、他のスキルやハーネスのゲスト側ランタイムを汚さない(誤操作の隔離)。
- 注意: 「組み込みメソッドは root ボックスで動く」ので、`Hash#each` を差し替えても `Hash#map` には効かない。LLM にこの直感に反する挙動を説明しておく必要がある。
- Box を使わない代替: スキルごとに `Module.new` + `set_temporary_name` + `module_eval(src, "skills/x.rb")`。monkey patch の分離は得られない。

### Gaps
- Box と Ractor の併用可否、Box と `Fiber::Scheduler` の相互作用は確認していない。
- Zeitwerk が Box 内で動くかは未確認(ActiveSupport の既知問題から見て怪しい)。

---

## (9) マルチエージェントの分離

### Takeaway
Ractor(4.0 で `Ractor::Port` ベースに刷新、`Ractor#value`/`join`/`monitor`)は、同一プロセス内の複数エージェントを **共有可能でない状態の取り違え** から守る仕組みとして使える。4.1 では `alive?`、`timeout:`、per-Ractor GC、「クラスは所有 Ractor しか変更できない」、構造化された monitor メッセージが加わり、隔離が強くなる。それでもセキュリティ境界ではない(同一プロセス・同一アドレス空間、C 拡張は共有)。

### Cited Findings
- 4.0.7 の Ractor: 特異メソッドは `[]`, `[]=`, `count`, `current`, `main`, `main?`, `make_shareable`, `new`, `receive`, `select`, `shareable?`, `shareable_proc`, `shareable_lambda`, `store_if_absent`。インスタンスメソッドは `<<`, `close`, `default_port`, `join`, `monitor`, `unmonitor`, `value`, `name`。`Ractor::Port` は `<<, close, closed?, receive, send` — [local c1.rb]
- `Ractor::Port` へ frozen なハッシュを送り、`r.value` で戻り値を得られた。`r.monitor(port)` は異常終了時に `:aborted` を送る — [local c2.rb]
- 外側の可変な local を参照するブロックでは `Ractor.new` が `ArgumentError: can not isolate a Proc because it accesses outer variables (s).`。`Ractor.shareable_proc{ x+1 }` は値をキャプチャして 2 を返す — [local c2.rb]
- 4.1: `Ractor.new` が `shareable_proc` と同様にブロックを isolate する(再代入されない外側の local は読める)(#22444)。`Ractor#alive?`(#22441)。`monitor` は `[ractor, :exited]`/`[ractor, :aborted]` を送るようになる(GH-18805)。`Ractor#value` の 2 回目は `Ractor::Error`。experimental 警告が消える(#22732)。per-Ractor GC(#22227)。クラス/モジュールは所有 Ractor しか変更できず、それ以外は `Ractor::IsolationError`(#22226)。非 main Ractor では `at_exit` が例外になる(#22139)。`rb_gc_register_address`/`rb_global_variable` が Ractor スコープになる(#22277)— [4.1 NEWS](https://github.com/ruby/ruby/blob/master/NEWS.md)
- 4.1: `Thread::Monitor` がコアクラスになる(#21788)— [4.1 NEWS](https://github.com/ruby/ruby/blob/master/NEWS.md)

### Inferences
- 1 エージェント = 1 Ractor という構成は、「サブエージェントが親の状態を勝手に書き換えない」という協調的な規律と、メッセージを Data(shareable)に限定する型的な規律を与える。4.1 の「クラスは所有 Ractor のみ変更可」は、サブエージェントの monkey patch が他に波及するのを VM レベルで止める点で、Box よりも強い衛生になる。
- 監督木(supervisor tree): `Ractor#monitor` + Port で、Erlang 風に「子エージェントが abort したらホストへ報告」が書ける。
- それでも資源枯渇(メモリ、CPU)は共有なので、敵対的になりうるサブエージェントは別プロセス/別 wasm インスタンスにする。

### Gaps
- Ractor と `Ruby::Box` の組み合わせ、Ractor 内での `require` 制約(`Ractor._require` の存在は確認)の詳細は未調査。
- per-Ractor GC で Ractor 単位のメモリ予算(`GC.stat` の Ractor ローカル値)が取れるかは、4.1 実機で未確認。

---

## (10) ホスト–ゲストのオブジェクトプロトコル

### Takeaway
プロトコル設計の素材は三系統ある: (a) DRb(リモートオブジェクト参照。2.2.3 がバンドル gem)。オブジェクト参照モデルの先例にはなるが、プロトコルが Marshal ベースで、信頼境界には不適。(b) Ractor ポート風の **値だけのメッセージ**(Data + make_shareable)を JSON/MessagePack に写したもの。(c) ruby.wasm の JS interop(`require "js"`, `JS.global`)が示す「ゲストからホストオブジェクトを proxy で呼ぶ」モデル。推奨は (b) を基本とし、ホスト資源は (c) 風の不透明ハンドル proxy で表すこと。

### Cited Findings
- `drb` 2.2.3 がロードできる(4.0 ではバンドル gem)— [local c3.rb]
- ruby.wasm: `@ruby/4.0-wasm-wasi` は「CRuby 4.0 built on WASI with JS interop support」。例は `require "js"; JS.global[:document].write ...`。ターゲットは `wasm32-unknown-wasip1`(WASI Preview1)。制限として「the current WASI target build does not yet support Thread related APIs」「there is no support for networking」 — [ruby/ruby.wasm README](https://github.com/ruby/ruby.wasm)
- Ractor のメッセージングは「共有可能なら参照、それ以外は copy/move」で、`make_shareable` は深く freeze する — [local c2.rb/c3.rb]

### Inferences
- プロトコルの形(推奨):
  - ゲスト → ホスト: `Request = Data.define(:id, :cap, :op, :args, :intent)`。`intent` は Prism で抽出したスニペット要約。JSON/MessagePack で直列化する(Marshal は使わない。Marshal の load は任意クラスのインスタンス化になるため、ホスト側で受けてはいけない)。
  - ホスト → ゲスト: `Response = Data.define(:id, :ok, :value, :error)`。value は純データ、またはホストが発行した不透明ハンドル(`{"$cap": "fs:42"}`)。ゲスト側ではハンドルを BasicObject proxy に materialize する。
  - 中断: ゲストは `Fiber.yield` で待ち、ホストの承認待ちを表現する。
- wasm 構成では、ホスト関数(WASI import または ruby.wasm の JS interop)がこの RPC の物理層になる。wasm にはネットワークもスレッドも無い(README)ので、作用は全部ホストのインポートを通る。これがセキュリティ上の利点であり、「ゲスト VM 内の機構は協調的でよい」という前提を支える。
- DRb の `DRbUndumped`(参照渡し)/ 値渡しの区別は、ハンドル proxy と値の区別の設計上の先例として参考になるが、DRb 自体をホスト境界に使うべきではない。

### Gaps
- ruby.wasm の JS interop の詳細 API(`JS::Object`, `await`, ホスト側 `RubyVM#eval`/`evalAsync`/`wrap`)と WASI component model 対応は、README からは確認できなかった。npm パッケージの README を読む必要がある。私の記憶では `JS::Object#call`、`method_missing` による呼び出し、`JS::Object#await` があるが、未検証。
- DRb の 4.0 での既定 ACL/安全性の扱いは確認していない。

---

## 横断: CRuby に特有/新しいもの、および Python・JS との比較

### Takeaway
CRuby で目立つのは、(1) 色付き関数(colored function)にならない Fiber による同期スタイルの中断/再開、(2) 字句スコープの refinements が `send`/`method` まで効くこと、(3) Prism のノードを言語組み込みのパターンマッチで調べられ、4.1 では実行中メソッドから構文木に戻れること(`syntax_tree`)、(4) `Ruby::Box` によるファイル単位の monkey patch 分離、(5) Ractor の値/共有可能性の型的規律と port/monitor、(6) eval 時点の `:script_compiled` フックと Coverage `eval: true`。Python・JS にも対応物はある(audit hooks、sub-interpreters、Proxy、SES/Compartment)。どちらの言語でも、プロセス内の機構を「セキュリティではない」と明言している点は CRuby と同じ。

### Cited Findings
- refinements が `send`/`public_send`/`method`/`bind_call` まで効く — [local c2.rb]
- `:script_compiled` が eval ソースを渡す — [local c2.rb]
- 4.1 `Method#syntax_tree` 等 — [Feature #21795](https://bugs.ruby-lang.org/issues/21795)
- Python PEP 578(Runtime Audit Hooks, 3.8)は `sys.addaudithook` で `open`/`exec`/`compile`/`socket` などのイベントを監視できるが、PEP 自身が sandbox ではないと明言している — [PEP 578](https://peps.python.org/pep-0578/)(not re-fetched)
- Python PEP 734(stdlib の multiple interpreters。3.14 で `concurrent.interpreters`)— [PEP 734](https://peps.python.org/pep-0734/)(not re-fetched)
- JS: TC39 ShadowRealm(stage 2.7 時点で未出荷)、Hardened JS / SES の `lockdown()`/`harden()`/`Compartment` — [proposal-shadowrealm](https://github.com/tc39/proposal-shadowrealm), [endojs/endo SES](https://github.com/endojs/endo/tree/master/packages/ses)(not re-fetched)

### Inferences(比較表)
| ハーネス機能 | CRuby | Python | JS |
|---|---|---|---|
| parse/AST | Prism(4.0)、`Ruby::Prism`+`syntax_tree`(4.1, exp.)| `ast` モジュール(安定、`ast.unparse`)。実行中の関数からは `inspect.getsource` → 再 parse | acorn 等の外部パーサ(言語組み込みの AST API は無い)|
| 作用の監査フック | 専用の audit hook は無い。TracePoint `c_call`、`Fiber::Scheduler` のブロッキングフックで代用 | PEP 578 audit hooks(作用単位のイベント名が付いていて、この点は Python が上)| 無し(Proxy や API ラップで代用)|
| 中断/再開 | Fiber(関数の色付けなし)| generator/asyncio(色付き)| async/await(色付き)|
| 字句スコープの API 差し替え | refinements(Ruby 独自)| 無し | 無し(SES Compartment のグローバル差し替えが近い)|
| 同一プロセス内の分離 | Ractor、Box(exp.)| sub-interpreters(PEP 734)| Worker、ShadowRealm(未出荷)、SES Compartment |
| オブジェクト凍結 | `freeze`、`Ractor.make_shareable`(深い)| 基本的に無し(frozen dataclass は浅い)| `Object.freeze`(浅い)、SES `harden`(深い)|
| ヒープ内省 | `ObjectSpace` + objspace の dump/alloc trace | `gc.get_objects`、`tracemalloc` | V8 heap snapshot(DevTools プロトコル)|
- 正直な評価: 作用の監査(どの API がどの引数で呼ばれたか)は Python の PEP 578 が設計上一段上で、CRuby に同等品は無い。これはホスト側 RPC に寄せることで補う。逆に、Fiber の色付きでない中断と refinements の字句スコープ方言は、他の二言語に無い CRuby の強みで、ゲスト側ハーネスの「LLM が書きやすい API」に直結する。
- セキュリティ境界は三言語とも同じ結論になる: プロセス内機構はセキュリティ境界ではない(Python の PEP 578 の明言、Ruby::Box ドキュメントにセキュリティ保証が無いこと、依頼側の escape 実験)。

### Gaps
- Python・JS の項目はこのセッションで一次資料を取得し直していない(上記 URL は既知の一次資料)。ShadowRealm の現時点のステージは要再確認。
