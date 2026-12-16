# PoC: ruby.wasm(CRuby → WebAssembly)を「長寿命・永続・サンドボックス化されたエージェントセッション」として使えるか

実施日: 2026-12-16。すべて実際に実行した。数値はこの環境(Linux 6.14, Node v26.14.0)での実測で、1 回〜数回の計測にすぎない(統計的な扱いはしていない)。

凡例:
- **[実測]** = スクリプトを実行して得た出力そのもの、またはそこから直接読み取れる事実。
- **[解釈]** = 実測からの推論、またはソースを読んで得た理解(実行で確認していないもの)。

## 環境と入手物

| もの | 版 | 入手元 | 置き場所 |
|---|---|---|---|
| `@ruby/wasm-wasi`(JS API: `RubyVM`) | 2.10.1 | npm(`--ignore-scripts`) | `<scratch>/poc_wasm/downloads/npm1/node_modules/` |
| `@ruby/4.0-wasm-wasi`(`ruby+stdlib.wasm`, 32,555,374 B) | 2.10.1 | npm | 同上 |
| `@bjorn3/browser_wasi_shim` | 0.4.2 | npm | 同上 |
| ruby.wasm の command ビルド `ruby-4.0-wasm32-unknown-wasip1-minimal` | 2.10.1 | GitHub release ruby/ruby.wasm | `.../poc_wasm/downloads/rubywasm40min/` |
| wasmtime CLI | 48.0.11 | GitHub release bytecodealliance/wasmtime | `.../poc_wasm/downloads/wasmtime/` |
| wasmtime-py(`wasmtime` PyPI) | 51.0.0 | `uv pip install --target` | `.../poc_wasm/downloads/pywasmtime/` |

- npm で入手できた最新の Ruby 版パッケージは `@ruby/4.0-wasm-wasi`(と `head`)。ゲスト内で表示される版は `RUBY_VERSION` = `4.0.0`、`ruby 4.0.0 (2025-12-25 revision 553f1675f3) +PRISM [wasm32-wasi]` **[実測]**。ネイティブの 4.0.7 ではない。
- `@ruby/4.0-wasm-wasi@2.10.1` の tarball には `dist/esm`・`dist/cjs` が無く(`package.json` の exports はそれらを指している)、`.wasm` と UMD バンドルしか入っていない **[実測: ls]**。そこで `@ruby/wasm-wasi/dist/esm/vm.js` の `RubyVM` と 4.0 の `ruby+stdlib.wasm` を組み合わせて使った。
- 自作スクリプトはすべて `<scratch>/poc_wasm/scripts/` にある。共通ハーネスは `harness.mjs`。
  - 内容: `RubyVM` を `browser_wasi_shim` 上で起動する(preopen なし、env 空、stdin 空)。オプションで次の 3 つを差し込める。
    - WASI の `clock_time_get` / `random_get` の差し替え
    - `rb-js-abi-host` import の whitelist 化(以下「hardened」)
    - セッション用 `Binding`
  - `RubyVM.instantiateModule` は内部で `new RubyVM()` を固定で呼ぶため、`getImports` を override したサブクラスを使えるよう、インスタンス化の 10 行ほどを自前で書き直した。
- 出力ログは `<scratch>/poc_wasm/*_out.txt` にある。

---

## A. 1 インスタンスを多ターン生存させ、ローカル変数・オブジェクトを持ち越せるか

**判定: works**

### やったこと
`scripts/a_persist.mjs`(出力: `a_out.txt`)。
- 1 つの `RubyVM` を作り、続けて `vm.eval` を何度も呼んだ。
- ターン用ヘルパ `makeSession` も用意した。`$__session_binding = TOPLEVEL_BINDING.dup` を 1 回だけ作り、以後は各ターンのコードを base64 で渡して `$__session_binding.eval(...)` する。ホストのコード文字列を Ruby リテラルへ埋め込むときの injection を避けるためである。

### 実際の出力(抜粋)[実測]
```
wasm size=32555374 bytes, WebAssembly.compile=45.7 ms
instantiate+init (5 runs, ms): 240.1, 421.4, 398.9, 420.8, 158.6
RUBY_VERSION: 4.0.0 wasm32-wasi
plain vm.eval, local from previous call -> "local-variable"
plain vm.eval, globals/classes/ivars persist -> [1, "hi", :x]
turn> x = 10  =>  10
turn> y = x * 2  =>  20
turn> acc = []; acc << y; acc  =>  [20]
turn> obj = Struct.new(:a, :b).new(1, 'two')  =>  #<struct a=1, b="two">
turn> acc << obj.b; [x, y, acc, obj.to_a].inspect  =>  [10, 20, [20, "two"], [1, "two"]]
turn> def helper(n) = n + 1; helper(x)  =>  11
turn> local_variables.sort.inspect  =>  [:acc, :obj, :plain_local, :x, :y]
turn raised (host caught): (turn):1:in '<main>': boom (ArgumentError)
after error, x = 10
vm.eval('1'): 9.1 us/call (n=2000)
session.turn('x + 1') (binding eval + base64 decode): 25.3 us/call (n=2000)
session.turn('acc.size') + toString(): 21.4 us/call (n=2000)
session.turn(100-line snippet): 89.1 us/call (n=300)
linear memory after session: 339738624 bytes (324.0 MiB)
```

### 数値 [実測]
- `WebAssembly.compile`(32.5 MB): 45.7 ms。V8 の遅延コンパイルなので、実コードの最適化コストはこの値に含まれない。
- インスタンス化 + `ruby-init` + bundle setup: 158.6〜421.4 ms(同一プロセス内で 5 回。ばらつきが大きい)。
- ターン 1 回あたりのオーバーヘッド: 素の `vm.eval('1')` が 9.1 µs、Binding 経由のターンが 21〜25 µs、100 行のスニペットが 89 µs。
- 線形メモリは起動直後から約 320 MiB(fresh: 335,282,176 B)。

### 注意点
- **[実測]** 素の `vm.eval` でも、前回の呼び出しで作ったローカル変数が見えた(`defined?(plain_local)` → `"local-variable"`)。ただしこの挙動を保証する文書は確認していない。セッションのスコープを明示的に管理するには、自前の Binding を持つ方が確実である **[解釈]**。
- **[実測]** ターン内で例外が起きても、ホスト側で JS 例外として捕まり、セッションは生きたまま残る(`x` は 10 のまま)。
- **[解釈]** `vm.eval` は同期呼び出しで、Node のイベントループをブロックする。打ち切りについては C を参照。

---

## B. ゲストはホストが渡した関数だけを呼べるか(ホスト側ツールディスパッチ)。FS/NW を遮断できるか

**判定: works with caveats**。既定の設定のままでは不可で、`rb-js-abi-host` の import 群をホストが whitelist に差し替えれば可能になる。

### やったこと
`scripts/b_tools.mjs`(出力: `b_out.txt`)と `scripts/harness.mjs` の `hardenImports`。

- WASI は `browser_wasi_shim` を使い、fd 0/1/2 だけを渡した。PreopenDirectory は無く、env も空にした。stdlib は `ruby+stdlib.wasm` 内の wasi-vfs に同梱されているので、ホストの FS は不要である。
- **[解釈: ソース読解 `@ruby/wasm-wasi/dist/esm/vm.js`]** 既定の `getImports` は、ゲストに次のものを与える。
  - `globalThis` そのもの
  - `evalJs`(= `Function(code)()`)
  - 任意オブジェクトへの `Reflect.get` / `Reflect.apply` / `Reflect.set`
- `RubyVM` のサブクラスで `getImports` を override し、次のように差し替えた。
  - `globalThis` → frozen で null-prototype の **capability root**。メンバーは登録したツール名だけである。
  - `reflectGet` → root の自前プロパティだけを返す。プリミティブに対しては常に `undefined` を返す(`JS::Error#message` が `.stack` を読むため)。それ以外は拒否する。
  - `reflectApply` → 登録ツールのマーカー関数に対してだけ許す。引数もプリミティブに限る。呼び出しは journal に記録し、ホストのポリシー関数で可否を決める。戻り値は文字列化してから返す。
  - `evalJs` → js gem が `require "js"` の時点で評価する 4 つの定数(`return undefined` / `null` / `true;` / `false;`)だけを許す。
  - `procToJsFunction` / `rbObjectToJsRbValue` → 中身の無い frozen オブジェクトを返す(最初は throw していたが、そうすると Ruby VM が bug report を出して壊れた **[実測]**)。
  - 失敗値は JS の Error オブジェクトではなく **文字列プリミティブ** で返す。`e.constructor.constructor` → `Function` という経路を断つためである。
  - その他の import は拒否するか、throw する。

### ゲストのコードとホストの journal [実測]
```
guest> require "js"; tools = JS.global; tools.to_s                  => [capability root]
guest> note = tools.call(:read_note, "todo").to_s                   => buy milk
guest> sum = tools.call(:add, 2, 40).to_s.to_i; [note, sum].inspect => ["buy milk", 42]
guest> begin; tools.call(:read_note, "secret"); rescue => e; ...    => JS::Error: tool error: policy: read of 'secret' denied
guest> begin; tools.call(:delete_everything); rescue => e; ...      => JS::Error: tool error: policy: not allowed
guest> tools[:process]                       => JS::Error: denied: get object.process
guest> JS.eval("return process")             => JS::Error: denied: evalJs(return process)
guest> tools[:read_note][:constructor]       => JS::Error: denied: get function.constructor
guest> tools[:__proto__]                     => JS::Error: denied: get object.__proto__
guest> tools.call(:add, tools, 1)            => JS::Error: denied: apply add with non-primitive arg
guest> tools.call(:add, proc { 1 }, 1)       => JS::Error: denied: apply add with non-primitive arg
guest> JS::Object.wrap(Object.new)[:constructor] => JS::Error: denied: get object.constructor
guest> tools[:x] = 1                         => JS::Error: denied: set
guest> File.read("/etc/passwd")              => Errno::ENOENT ... /etc/passwd
guest> Dir.entries("/")                      => Errno::ENOENT ... dir_initialize - /
guest> File.write("/tmp/x", "y")             => Errno::ENOENT ... /tmp/x
guest> `id`                                  => ArgumentError: string contains null byte
guest> system("id").inspect                  => true      ← 下の注意を参照
guest> require "socket"                      => LoadError: cannot load such file -- socket
guest> ENV.to_h.inspect                      => {}

HOST JOURNAL:
 {"kind":"tool","tool":"read_note","args":["todo"],"result":"buy milk"}
 {"kind":"tool","tool":"add","args":[2,40],"result":"42"}
 {"kind":"tool","tool":"read_note","args":["secret"],"error":"policy: read of 'secret' denied"}
 {"kind":"tool","tool":"delete_everything","args":[],"error":"policy: not allowed"}
 {"kind":"denied","what":"get object.process"}
 {"kind":"denied","what":"evalJs(return process)"}
 {"kind":"denied","what":"get function.constructor"}
 ... (procToJsFunction / rbObjectToJsRbValue / set も denied として記録)
```

### 注意点
- **[実測: `scripts/b2_system.mjs`, `b2_out.txt`]** `system("id")` と `system("exit 3")` は、どちらも `true` / `#<Process::Status: pid -1 exit 0>` を返した。そのとき呼ばれた WASI 呼び出しは `fd_fdstat_get` だけだった。プロセスは起動していないのに成功を返すスタブである。`IO.popen` とバッククォートは `ArgumentError: string contains null byte`、`fork` は `NotImplementedError` になる。**LLM が「コマンドは成功した」と誤認する原因になる**ので、ハーネス側で `system` / `spawn` を明示的に上書き(raise)すべきである **[解釈]**。
- **[解釈]** 安全性は whitelist 実装の正しさに依存する。`rb-js-abi-host` の import は 21 個あり、ruby.wasm の版が上がって import が増えたら追従が必要になる。初期状態を「すべて拒否」にしておくこと(この PoC では、未知のキーは throw する)が前提である。
- **[解釈]** ツール呼び出しはゲストから見て同期呼び出しである。ホスト側で非同期 I/O を行うには、ruby.wasm の asyncify(`evalAsync` / `JS::Object#await`)が要る。これは今回検証していない(not tested)。

---

## C. 決定性フック(時計・乱数)と、決定的な打ち切り

**判定**:
- 時計・乱数の制御 = **works**(Node / browser_wasi_shim と wasmtime-py の両方)
- 決定的な打ち切り = **works**(wasmtime の fuel と、clock/random の差し替えを併用した場合)
- Node での打ち切り = **works with caveats**(wall-clock ベースで worker ごと kill するので、非決定的かつ状態は失われる)

### C-1. Node: WASI の `clock_time_get` / `random_get` 差し替え
`scripts/c_node_det.mjs`(出力: `c_node_out.txt`)。REALTIME は epoch 1.7e18 ns から始め、呼ばれるたびに +1 ms 進める。MONOTONIC も同様に 1 ms 刻みにした。`random_get` は seed 42 の xorshift64* にした。

```
deterministic instance A
  turn1: ["2023-11-14 22:13:20.002000000", 0.003, 743100, 589, [6, 7, 8, 4, 3, 5, 1, 2], "20b6f07c", 557801490, 721106982, 1700000000.004]
  turn2: ["2023-11-14 22:13:20.005000000", 0.006, 70702, 370, [8, 2, 1, 5, 7, 3, 6, 4], "3e18ece7", 557801490, 721106982, 1700000000.007]
  wasi calls during boot=12, total=26: clock_time_get=7 random_get=9
deterministic instance B (fresh instance, same seed)   ← A と完全一致
A == B: true
default instance C / D (実時計・crypto 乱数)
C == D: false
```
各項目は順に `Time.now`、`CLOCK_MONOTONIC`、`rand`、`Random.new.rand`、`shuffle`、`SecureRandom.hex`、`"abc".hash`、`{..}.hash`、`Time.now.to_f` である **[実測]**。`String#hash` の seed も `random_get` から来るので、同じ値になる。

### C-2. wasmtime: fuel による打ち切り
- CLI: `scripts/c_fuel.sh`(出力: `c_fuel_out.txt`)。
- 埋め込み: `scripts/c_wasmtime_det.py`(wasmtime-py、出力: `c_wasmtime_out.txt`)。`Linker.define_wasi()` の上から `clock_time_get` / `random_get` を Python 関数で shadow し、`store.set_fuel(N)` を設定した。preopen は無い。

```
# CLI, fuel=1e9, 1 反復ごとに syswrite → 最後に出力した i
5323 5320 5322 5322 5322 5322 5322 5322          ← 毎回わずかにずれる(非決定)
# CLI, 20000 反復ごとに出力: fuel=2e9 → 3 回とも last=720000、fuel=5e9 → 3 回とも last=2640000(粒度が粗いので一致して見える)

# wasmtime-py, fuel=1e9, clock/random を差し替え
det1: stop=trap fuel_left=0 first='time=2023-11-14 22:13:20.003000000 rand=619413 hash=342827601 mono=0.004' last_i=5279 wall=446ms clock_calls=28 random_calls=2
det2: ... 同一 ... last_i=5279
det3: ... 同一 ... last_i=5279
# wasmtime-py, fuel=1e9, 差し替えなし
real1: ... rand=754355 hash=347040087 ... last_i=5287
real2: ... rand=511170 hash=404745514 ... last_i=5286
real3: ... rand=516967 hash=-200047314 ... last_i=5283
```
- **[実測]** fuel を使っても、clock と random がホスト由来の実値のままだと、止まる位置が数反復ずれる。両方を固定すると、3 回とも同じ反復(5279)で trap した。
- **[解釈]** ずれの原因は、乱数から決まるハッシュ seed などで実行パスが変わることだと考えられる。この PoC ではずれの原因そのものは特定していない。いずれにせよ、決定的な打ち切りには「fuel と clock/random の固定」が両方要る。
- **[実測]** wasmtime-py で command ビルド(27 MB)の `Module.from_file` にかかった時間: 5097 ms / 5075 ms(Cranelift、キャッシュなし)。
- wasmtime の `-W timeout=300ms`(wall clock)では、最後に出た行が 2500000 / (空) / 2560000 と毎回変わった **[実測]**。

### C-3. Node: wall-clock の予算で打ち切る
同じスクリプトの後半で、セッションを `worker_threads` の Worker 内で動かし、暴走ターン(`loop { x += 1 }`)が予算を超えたら `worker.terminate()` した。
```
budget 100 ms: runaway turn killed; terminate() took 14.2 ms; elapsed since turn start 114.7 ms; host event loop alive
budget 500 ms: runaway turn killed; terminate() took 13.3 ms; elapsed since turn start 513.7 ms; host event loop alive
```
- **[解釈]**
  - Node(V8)には fuel も epoch も無い。そのため打ち切りは wall-clock 頼みで非決定的であり、しかもインスタンスごと失われる。
  - セッションを残したいなら、ターンの開始前に D の snapshot を取り、打ち切った後に復元するという組み合わせになる。
  - 決定的な打ち切りを Node で実現するには、wasm バイナリに fuel カウンタを計装する必要がある。これは試していない(not tested)。

### 注意点
- **[解釈]** 決定的な時計にすると `SecureRandom` も予測可能になる。ゲスト内で秘密情報を生成させない前提が要る。
- **[解釈]** 時計を「呼び出し回数で進める」方式なので、ゲストのコードが変われば時刻列も変わる。リプレイ用途なら、同じコード列を同じ順序で流すことが前提になる。

---

## D. 線形メモリの snapshot と、新インスタンスへの復元

**判定: works with caveats**。メモリだけをコピーする方式では、Ruby レベルの状態は戻るが GC で壊れる。ホスト側の JS ハンドル表も一緒に保存・復元し、復元先ではゲストのコードを 1 行も実行しない方式にすると、hardened 構成で動いた。

### D-1. メモリだけをコピー(`scripts/d_snapshot.mjs`、出力: `d_out.txt`)
A プロセスでセッションを作った後、`memory.buffer` を丸ごとファイルに保存した。別の Node プロセスで fresh boot(`ruby-init` を実行)したインスタンスを用意し、メモリを上書きした。
```
snapshot: raw=335675392 bytes (320.1 MiB) copy=124.5 ms; gzip(level1)=9688169 bytes (9.2 MiB) in 273 ms
restore into fresh instance in pid 23995: fresh mem=335282176 snapshot=335675392 write=24.8 ms
B turn> [x, name, list].inspect => [123, "snap", [1, 4, 9, 16, 25]]
B turn> c.tick => 5                       (A で 4 まで進めた Counter の続き)
B turn> gen.next => 3                     (Fiber ベースの Enumerator の続き)
B turn> closure.(1000) => 1123
B turn> local_variables.sort.inspect => [:c, :closure, :g, :gen, :h, :list, :name, :x]
B turn> y = x * 2; GC.start; ... => RAISED: handle index not valid
B turn> Array.new(200_000) { ... }.size => RAISED: Something went wrong in Ruby VM: RuntimeError: unreachable
```
- **[実測]** 以前のターンで作った変数・オブジェクト・クロージャ・途中まで進めた Enumerator(Fiber)は、別プロセスの新インスタンスで見えた。
- **[実測]** その後 GC が走ると `handle index not valid` が出て、以降は VM が `unreachable` で壊れた。hardened 構成でも同じだった。
- **[解釈: ソース読解 `bindgen/legacy/rb-js-abi-host.js`, `intrinsics.js`]** ゲストが持つ JS 値(`JS::Undefined` などの定数、`JS.global`)は、**ホスト側 JS の Slab のインデックス**として wasm メモリ内に残っている。新しいインスタンスの Slab は空なので、GC で `JS::Object` が解放されるときの `resource_drop_js-abi-value` が無効なインデックスに当たる。さらに、復元先で事前に `ruby-init` した時点で作られた `RbAbiValue` は、FinalizationRegistry 経由で後から復元後のメモリに対して drop される可能性がある。

### D-2. メモリと JS ハンドル表を両方保存・復元(`scripts/d_snapshot2.mjs`、出力: `d2_out.txt`)
- 保存側: `Slab.prototype.insert` をフックして JS 側のハンドル表を特定する。そのうえで各スロットを記述子に直列化し、メモリと一緒に保存する。記述子の種類は `{root}`、`{tool: name}`、`{inert}`、プリミティブである。
- 復元側: インスタンス化した後、`_initialize` も `ruby-init` も **一切呼ばずに** メモリを上書きする。そのうえでハンドル表を、新しいプロセスの capability root / ツール関数に再水和(rehydrate)する。
```
saved: memory 335675392 bytes, JS handle table: 8 slots, 7 live: [{"undef":true},{"prim":null},{"prim":true},{"prim":false},{"root":true},{"tool":"whoami"},{"prim":"tool-in-pid-39076"}]
restored in pid 39204: instantiate(no guest code)=38.9 ms, total restore=146.6 ms
B> [x, name, list].inspect => [123, "snap", [1, 4, 9, 16, 25]]
B> c.tick => 5
B> gen.next => 3
B> closure.(1000) => 1123
B> h.dig(:a, 1, :b) => deep
B> local_variables.sort.inspect => [:c, :closure, :gen, :h, :list, :name, :tools, :x]
B> tools.call(:whoami).to_s => tool-in-pid-39204          ← 保存前の `tools` が新プロセスのツールに繋がる
B> tools.call(:add, 2, 3).to_s => 5
B> JS.eval("return process") => denied: evalJs(return process)
B> y = x * 2; GC.start; [y, GC.count].inspect => [246, 1]
B> Array.new(200_000) { |i| "s#{i}" }.size => 200000
B> GC.start; JS.global.call(:add, 40, 2).to_s => 42
B> 3.times.map { GC.start; Array.new(50_000) { "z" * 10 }.size }.sum => 150000
journal B: [whoami, add(2,3), denied evalJs, add(40,2)]
```
- 圧縮済み snapshot ファイル: 9,688,626 B。復元(インスタンス化 + 320 MiB の書き込み + 表の再構築)にかかった時間: 146.6 ms / 151.3 ms(2 回)**[実測]**。

### 注意点
- **[実測: `scripts/d_inspect.mjs`]** `ruby+stdlib.wasm` は global を 1 つも export していない(export は memory 1 個と関数 24 個)。`__stack_pointer` や asyncify の状態といった可変の内部 global は、JS からは保存できない。
  - **[解釈]** 今回うまくいったのは、ターンとターンの間(export 呼び出しの外)という静止点で snapshot を取ったからである。この時点では、スタックポインタは初期値に戻っていると考えられる。ターンの実行中(ホスト関数呼び出しの最中など)に snapshot を取ることはできない。
- **[解釈]** 既定(非 hardened)の interop では、ハンドル表の中身が任意のホストオブジェクト(`process` など)になる。それらは直列化できないので、この方式は使えない。hardened 構成で、ハンドルがプリミティブと capability に限られていることが前提になる。
- **[解釈]** WASI shim 側の状態(開いている fd、決定的時計の tick、PRNG の状態)はメモリの外にある。今回は fd 構成が同一なので問題にならなかったが、決定的なリプレイと組み合わせるなら、tick と PRNG の状態も snapshot に含める必要がある。この PoC の d_snapshot2 では含めていない。
- **[解釈]** ruby.wasm の内部実装(Slab のレイアウト、bindgen legacy)に依存したハックである。公式 API ではない。
- **[解釈]** 1 snapshot あたり、生データで約 320 MiB をコピーする。差分 snapshot は試していない。
- wizer 方式(ビルド時に初期化済みのメモリを焼き込む)は **not tested**。

---

## E. JS interop を有効なまま残した場合の脱出経路

**判定: 既定の設定ではサンドボックスにならない(確認済みの脱出あり)**

### 実測した脱出(既定の `RubyVM.instantiateModule` と同等、preopen なし)— `b_out.txt` の前半
```
guest> JS.global[:process][:version].to_s                    => v26.14.0
guest> JS.global[:process][:pid].to_s                        => 55900
guest> JS.global[:process].call(:getBuiltinModule, "fs").call(:readFileSync, "/etc/hostname", "utf8").to_s.strip
   => <host>                                                 ← ホストの FS を読めた
guest> JS.global[:process].call(:getBuiltinModule, "child_process").call(:execSync, "echo ESCAPED-from-guest-uid=$(id -u)").to_s.strip
   => ESCAPED-from-guest-uid=1001                            ← ホストでコマンドを実行できた
guest> JS.eval("return process.env.HOME").to_s               => ~
guest> File.read("/etc/hostname")                            => Errno::ENOENT   (WASI 側の遮断は効いている)
```
WASI で preopen を外しても、`require "js"` 経由でホストの全権限に届く **[実測]**。

### 経路の整理 [解釈: ソース読解と B での拒否ログ]
1. `globalThis` → `process.getBuiltinModule('fs' / 'child_process' / 'net')`: ホストの全権限に届く(実測で確認)。
2. `evalJs` = `Function(code)()`: 任意の JS を実行できる(実測で確認)。
3. `globalThis` を差し替えても、ゲストが手にした **任意の関数・オブジェクト** から `[:constructor][:constructor]` で `Function` に届く。具体的には次のものが入口になる。
   - ツール関数
   - エラーオブジェクト(既定の `wrapTry` は `failure` として JS の Error 本体を返す)
   - `procToJsFunction` が作る関数
   - `JS::Object.wrap` が作る `RbValue` インスタンス

   hardened 版では、これらの `get .constructor` がすべて denied として記録された。
4. ツールの戻り値としてホストのオブジェクト(配列、Promise など)を返すと、それも 3 の入口になる。この PoC では、ツールの戻り値を文字列に強制して塞いだ。
5. 資源の枯渇(`scripts/e_mem.mjs`、出力: `e_mem_out.txt`)**[実測]**:
   - ゲストの 1 GiB 文字列で、線形メモリは 320 → 1344 MiB に増え、ホストの RSS は 1511 MiB に達した。
   - `GC.start` の後もメモリは縮まなかった(1345 MiB)。
   - 3.5 GiB を要求すると `RangeError`(wasm32 の long の範囲)になった。
   - 深い再帰は `SystemStackError` で捕まり、セッションは生きていた。
   - **[解釈]** memory は module 内で定義されている(import ではない)ので、Node 側では上限を付けられない。wasmtime の埋め込みなら StoreLimits で制限できるはずだが、これは試していない。
6. 同期実行によるイベントループの占有(C-3): Worker に隔離しない限り、ホストが止まる。

### 推奨構成(実測の範囲から言えること)[解釈]
- 次の 3 点を併せて「ゲストからはホストが渡した関数しか呼べない」状態にする。B と D-2 で、この構成のまま動作した。
  - import の whitelist(既定は拒否)
  - capability root を 1 個だけ渡す
  - 引数と戻り値をプリミティブ(または JSON 文字列)に限る
- Node は、加えて次の 2 点を前提にする。
  - Worker 内で実行して wall-clock で打ち切る
  - ターンごとに snapshot を取る
- 決定的な打ち切り(fuel)とメモリ上限が必要なら、wasmtime を埋め込んだホストの方が向いている。ただし wasmtime では ruby.wasm の JS 用 import(`rb-js-abi-host`)が使えない。ツールディスパッチは、WASI の fd チャネルや独自 import として自作することになる(not tested)。

---

## まとめ表

| 問い | 判定 | 主な実測値 |
|---|---|---|
| A 永続セッション | works | 起動 159–421 ms、ターン 9–25 µs(100 行で 89 µs)、メモリ 320 MiB〜 |
| B ホスト関数だけを呼べるか | works with caveats(import の whitelist 化が必須。`system` が偽の成功を返す) | ツール呼び出しと拒否を journal で記録できた |
| C 時計・乱数 | works(Node / wasmtime-py) | 同じ seed の 2 インスタンスで出力が完全一致 |
| C 決定的な打ち切り | works(wasmtime fuel と clock/random の固定) / Node は wall-clock のみ | fuel=1e9 で 3 回とも i=5279(固定なしでは 5283–5287 とずれる)。Node の terminate は 13–14 ms |
| D snapshot/restore | メモリだけ: does not work(GC で壊れる) / メモリ + JS ハンドル表 + 復元先で初期化しない: works with caveats | 320 MiB(gzip 9.2 MiB)、別プロセスでの復元 147–151 ms |
| E 既定 interop の脱出 | 脱出あり(実測) | ホストの `fs` 読み取りと `child_process` の実行に成功 |
