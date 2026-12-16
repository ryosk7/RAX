# エージェント側 CRuby VM 内でのハーネス機能 PoC(協調的機能・正しさ・オーバーヘッド)

前提: セキュリティ境界は別プロセス/wasm 側にある。ここではエージェント側 VM の中で CRuby の機構が「協調的なハーネス機能」(受け入れ検査、effect の中断・記録・再生、最小権限の書き味、ホストオブジェクトのプロキシ、計量、world view、セッション再構築)として使えるかだけを試した。

- 実行環境: `ruby 4.0.7 (2026-09-15 revision 229531a6cf) +PRISM [x86_64-linux]`、Prism 1.9.0。4.1 preview は使っていない(必要な PoC が無かった)。gem の追加インストールなし(標準ライブラリのみ)。
- スクリプトと生の出力は `<scratch>/poc_invm/` にある(scratchpad なので消える可能性がある。出力は下にすべて転記した)。
- 凡例: **[測定]** = この節のスクリプトを実行して得た数値・挙動。**[解釈]** = そこからの推論。時間はすべて 1 台のマシンでの単発計測(中央値などを明記)で、ばらつきの統計はとっていない。

## まとめ表

| # | PoC | 判定 | 主要な測定値 |
|---|---|---|---|
| 1 | Prism 受け入れゲート | works with caveats | 200 行 / 10 KB: parse 0.69 ms, ゲート+書き換え+再 parse+トークン正規形+SHA256 3.15 ms(中央値) |
| 2 | Fiber による effect 中断・再生 | works with caveats | live→replay で結果一致・実ツール呼び出し 0 回。分岐 4 種すべて fail-stop。effect 1 回 2.78 µs(素の Fiber 往復 0.042 µs) |
| 3 | refinement スコープ付き capability | works with caveats | スコープ内は send/method/to_proc/instance_eval すべて可視、スコープ外は全部 NoMethodError。ただし define_method 経由と `eval("using ...")` で外へ持ち出せる |
| 4 | BasicObject+method_missing のホストプロキシ | works with caveats | 子プロセス+パイプ+JSON 9.40 µs/呼び出し、Ractor::Port 8.16 µs、ローカル直呼び 0.08 µs |
| 5 | 計量(TracePoint / Timeout / GC.stat) | works with caveats | :call x5.5–5.8, :line x9.2–9.6, :c_call x19–19.7。:c_call を一度でも有効にするとプロセス全体が以後約 2.3 倍遅くなる |
| 6 | LLM 向け world view | works | 8 変数で 621 文字 vs 生 inspect 735,038 文字(約 1:1184)。構築 4.4 ms |
| 7 | 永続セッション+ジャーナル再生 | works with caveats | ピン留めなしでは 3/3 回 state hash 不一致。seed+Time+pid+inspect+String#hash をピン留めすると 3/3 回一致 |

---

## PoC 1: Prism 受け入れゲート

**目的**: LLM のスニペットを Prism で parse し、禁止構文を拒否、`tools.*` 呼び出しを journal 付き effect 呼び出し `__effect__(:name, ...)` に書き換え、journal 用の正規形とハッシュを出す。parse+検査の時間を測る。

**スクリプト**: `<scratch>/poc_invm/p1_prism_gate.rb`

- `Prism::Visitor` のサブクラスで `CallNode`/`XStringNode`/`ConstantReadNode`/`ClassNode`/`ModuleNode`/`GlobalVariableWriteNode` を検査。
- 書き換えは位置(byte offset)ベースのソース編集。括弧あり・括弧なし(command call)・引数なしの 3 形を扱い、書き換え後に再 parse して構文が壊れていないことを確認。
- 正規形は 2 種: (a) `Prism.lex` のトークン列(コメント・改行除く)、(b) AST 正規形(ノード型+位置以外のフィールドを再帰的に並べたもの)。(b) は汎用版(`deconstruct_keys`)と、フィールドを絞った高速版を比較。

**出力**:

```text
== good
tools=[:read_file, :log, :done]
--- rewritten:
# read a file and count words
text = __effect__(:read_file, "README.md")
words = text.split   # comment
n = words.size
__effect__(:log, "n=#{n}")
r = words.map(&:upcase).send(:first, 3)
__effect__(:done)
canonical=text = __effect__ ( : read_file , " README.md " ) words = text . split n = words . size __effect__ ( : log , " n= #{ n }...
hash=2d9bacda16a95dfd
ast_hash=06a1ccfce4989d12 ast_canon_bytes=1707
== reformatted same program (whitespace, parens, comments differ):
text=__effect__(:read_file,  "README.md" )
words =   text.split
n = words.size
__effect__(:log, "n=#{n}")
r = words.map(&:upcase).send(:first,3)
__effect__(:done)
   token_hash=2d9bacda16a95dfd equal=true
   ast_hash=06a1ccfce4989d12 equal=true
== semantically changed (3->4): ast_hash=b805d97127d5e5e7 equal=false
== bad
L1: backtick
L2: banned call eval
L3: banned call system
L4: ObjectSpace.each_object
L4: ObjectSpace reference
L5: dynamic send
L6: reopen harness class Harness
L7: global write $stdout
L8: banned call binding
== timing (median of N runs). intake = parse+gate visitor+rewrite+reparse+Prism.lex token canon+sha256
fast canon equal across reformat: true
lines= 10 bytes=  495 ok=true parse_only_med=0.028ms intake(token-hash)_med=0.153ms p95=0.270ms ast_canon_generic_med=3.85ms ast_canon_fast+sha_med=0.083ms
lines= 50 bytes= 2497 ok=true parse_only_med=0.139ms intake(token-hash)_med=0.758ms p95=0.971ms ast_canon_generic_med=21.24ms ast_canon_fast+sha_med=0.433ms
lines=100 bytes= 5085 ok=true parse_only_med=0.315ms intake(token-hash)_med=1.553ms p95=1.835ms ast_canon_generic_med=44.61ms ast_canon_fast+sha_med=0.864ms
lines=200 bytes=10260 ok=true parse_only_med=0.667ms intake(token-hash)_med=3.261ms p95=3.731ms ast_canon_generic_med=92.35ms ast_canon_fast+sha_med=1.714ms
== known gaps of this naive gate (snippet -> accepted?)
  Kernel.eval("1")                                             accepted=true tools=[] rewritten=Kernel.eval("1")
  Kernel.system("ls")                                          accepted=true tools=[] rewritten=Kernel.system("ls")
  Object.const_get(:ObjectSpace).count_objects                 accepted=true tools=[] rewritten=Object.const_get(:ObjectSpace).count_objects
  IO.popen("ls")                                               accepted=true tools=[] rewritten=IO.popen("ls")
  x = tools; x.read_file("a")                                  accepted=true tools=[] rewritten=x = tools; x.read_file("a")
  tools&.read_file("a")                                        accepted=true tools=[:read_file] rewritten=__effect__(:read_file, "a")
  h = {m: :eval}; 1.then { Kernel.instance_method(:eval) }     accepted=false L1: dynamic instance_method
  self.class.send(:define_method, :foo) { }                    accepted=false L1: dynamic send
```

**判定**: works with caveats

**測定値** [測定]:
- 10/50/100/200 行(495/2497/5085/10260 バイト)で、`Prism.parse` のみ 0.031/0.144/0.310/0.685 ms、受け入れ一式(parse+visitor+書き換え+再 parse+lex 正規形+SHA256)0.160/0.772/1.511/3.152 ms(200 回の中央値)。
- AST 正規形: 汎用版(`deconstruct_keys` + `inspect`)は 200 行で 92.64 ms と遅い。フィールドを絞った版+SHA256 は 1.754 ms。
- 空白・括弧の付け方・コメントだけが違う同一プログラムは、トークンハッシュも AST ハッシュも一致した。リテラル 3→4 の変更では AST ハッシュが変わった。
- 禁止スニペット 8 行は 8 行とも検出された(1 行で 2 件のものあり)。

**注意点**:
- [測定] 素朴な名前ベースのゲートには穴がある: `Kernel.eval`, `Kernel.system`, `Object.const_get(:ObjectSpace)`, `IO.popen` は受理された。拒否リストを広げる(レシーバが定数の呼び出し、`const_get`, `IO`/`File`/`Process` など)ことは可能だが、拒否リストは協調的なガードレールにとどまる。
- [測定] `x = tools; x.read_file("a")` は静的な書き換えをすり抜ける(tools 呼び出しとして認識されない)。→ PoC 2 では実行時プロキシ(`tools` が BasicObject を返す)で同じ effect 経路に乗せており、静的書き換えは「journal に何が出るかの事前申告」として、実行時プロキシは「実際の経路」として両方必要というのが [解釈]。
- [測定] `tools&.read_file` は `__effect__` に書き換えられ、safe-navigation の意味は落ちる(tools が nil になることはないので実害は小さい、という [解釈])。
- [測定] `instance_method(:eval)` の拒否メッセージが "dynamic instance_method" になっており、エラー文言としては不正確(拒否自体は正しい)。
- トークン正規形は `foo(x)` と `foo x` の違いを区別する可能性がある(未検証)。書き換え対象外の呼び出しで括弧の有無を揃えたいなら AST 正規形を使う。

---

## PoC 2: Fiber による effect 中断と再生

**目的**: スニペットを Fiber の中で走らせ、ツール呼び出しごとに `Fiber.yield(effect)` で止め、外側のハーネスループが承認/拒否/記録済み結果の注入を決めて resume する。live 実行 → journal から再生(実ツール呼び出し 0 回)→ スニペット変更時の分岐検出(リクエストハッシュ不一致で fail-stop)を示す。

**スクリプト**: `<scratch>/poc_invm/p2_fiber_effects.rb`

- `Ctx#__effect__` が `Effect(seq, tool, args)` を yield し、返答 `[:ok, v]` / `[:denied, why]` を受け取る。`req_hash = SHA256(JSON([tool, args]))`。
- `tools` は `BasicObject` のプロキシで、`x = tools; x.write(...)` のような別名経由でも effect 経路を通る。
- journal は JSON に書き出して読み戻してから再生に使う(シリアライズ可能であることの確認)。

**出力**:

```text
#<Thread:0x00007e9a19cd12e8 (snippet):1 run> terminated with exception (report_on_exception is true):
p2_fiber_effects.rb:22:in 'Fiber.yield': attempt to yield on a not resumed fiber (FiberError)
	from p2_fiber_effects.rb:22:in 'Ctx#__effect__'
	from p2_fiber_effects.rb:15:in 'Ctx::ToolsProxy#method_missing'
	from (snippet):1:in 'block (2 levels) in Object#run'
live result: {pick: "delta", n: 5, t0: 1797417908.526525}
real calls during live: {now: 1, read_file: 1, rand: 1, write: 1}
journal (JSON, 319 bytes):
  {"seq":1,"tool":"now","req":"2e981a357c4e1614","reply":["ok",1797417908.526525]}
  {"seq":2,"tool":"read_file","req":"b34e1fdbb9babf31","reply":["ok","alpha beta gamma delta notes.txt"]}
  {"seq":3,"tool":"rand","req":"95b07ac2bdf11fc0","reply":["ok",3]}
  {"seq":4,"tool":"write","req":"e198c585eb4cf5f8","reply":["ok",5]}
replay result: {pick: "delta", n: 5, t0: 1797417908.526525}  equal=true
real calls during replay: 0
--- divergence cases
  arg changed: FAIL-STOP seq 4: request hash mismatch recorded=write/e198c585eb4cf5f8 now=write/9a0da3168372045a args=["out2.txt", "DELTA"]  (real calls=0)
  tool reordered: FAIL-STOP seq 1: request hash mismatch recorded=now/2e981a357c4e1614 now=read_file/b34e1fdbb9babf31 args=["notes.txt"]  (real calls=0)
  extra effect: FAIL-STOP seq 5: snippet made an extra effect now[]  (real calls=0)
  fewer effects: FAIL-STOP snippet finished after 3 effects, journal has 4  (real calls=0)
  pure code change (no effect change): replay OK result={pick: "delta", n: 5, t0: 1797417908.526525}
--- deny policy (writes denied)
  snippet got Denied exception: write: policy; real calls={now: 1, read_file: 1, rand: 1}
--- overhead: N effects via Fiber.yield vs direct method call
  live loop incl. proxy+Data+sha256+journal: 2.78 us/effect
  bare Fiber yield/resume round trip:       0.042 us/effect
  direct lambda call:                       0.016 us/call
--- caveat probes: effects inside nested fibers / threads
  Enumerator#next (external enum uses its own fiber): result=#<data Effect seq=1, tool=:read_file, args=["a"]> effects_journaled=0
  Thread: FiberError: attempt to yield on a not resumed fiber
  Enumerator internal iteration (each): result=["alpha beta gamma delta a"] effects_journaled=1
  Enumerator::Lazy: result=[4, 5] effects_journaled=2
--- mitigation: __effect__ checks it is on the root snippet fiber; else calls the harness handler synchronously
  Enumerator#next (external enum uses its own fiber): result="alpha beta gamma delta a" journaled=1 sync=1
  Thread: result="alpha beta gamma delta a" journaled=1 sync=1
  Enumerator internal iteration (each): result=["alpha beta gamma delta a"] journaled=1 sync=0
  Enumerator::Lazy: result=[5, 9] journaled=2 sync=0
```

**判定**: works with caveats

**測定値** [測定]:
- live 実行で実ツール呼び出し 4 回、journal 4 件(JSON で 320 バイト)。再生結果は live と一致(`equal=true`)、再生中の実ツール呼び出しは 0 回。
- 分岐: 引数変更 / 順序入れ替え / effect の追加 / effect の減少の 4 種すべてが fail-stop(実ツール呼び出し 0 回)。effect に影響しない純粋なコード変更は再生 OK。
- 拒否ポリシー(write 拒否)では、スニペット内に `Denied` 例外が上がり、write の実呼び出しは起きなかった。
- オーバーヘッド(200,000 回): プロキシ+Data+SHA256+journal 込みで 2.78 µs/effect、素の Fiber yield/resume 往復 0.042 µs、直接 lambda 呼び出し 0.016 µs(別の実行では 2.80 / 0.044 / 0.018 µs)。

**注意点**:
- [測定] **入れ子の Fiber で effect が横取りされる**: スニペットが外部イテレータ `Enumerator#next` の中で tool を呼ぶと、`Fiber.yield` は Enumerator 自身の Fiber に返り、**Effect オブジェクトがただの値としてスニペットに漏れ、journal に何も残らない**(`result=#<data Effect ...> effects_journaled=0`)。`Thread` の中で呼ぶと `FiberError`。内部イテレーション(`each`/`to_a`)と `Enumerator::Lazy` は問題なかった。
- [測定] 対策として「`Fiber.current` がルートのスニペット Fiber であるときだけ yield し、それ以外はハーネスのハンドラを同期的に呼ぶ」ようにすると、4 パターンすべてで effect が journal された。
- [解釈] 同期経路では Thread から並行に effect が来ると journal の順序が非決定的になる。再生の決定性を保つには、スニペット内のスレッド使用を受け入れゲートで禁止するか、effect に (thread id, スレッド内 seq) を付けて照合する必要がある。
- [解釈] 再生の照合単位は「effect 列」なので、effect を伴わない計算の変化は検出しない(意図通り)。状態の一致は PoC 7 の state hash で別途確認する。

---

## PoC 3: refinement によるスコープ付き capability

**目的**: `using` で字句スコープ内だけに capability(`String#http_get`, `Repo#write`)を与え、send / public_send / method(:x) / Symbol#to_proc / instance_eval / define_method などの間接経路でどう見えるかを記録する。最小権限の書き味の確認で、セキュリティではない。

**スクリプト**: `<scratch>/poc_invm/p3_refinements.rb`

**出力**:

```text
p3_refinements.rb:63: warning: #<#<Class:0x000074c435e2a658>:0x000074c435e2a6f8> has ancestors, but Refinement#import_methods doesn't import their methods
== RUBY 4.0.7
== inside `using` scope
direct: 'u'.http_get                           => OK "GET u -> 200"
direct: repo.write                             => OK :written
send(:http_get)                                => OK "GET u -> 200"
__send__(:http_get)                            => OK "GET u -> 200"
public_send(:http_get)                         => OK "GET u -> 200"
method(:http_get).call                         => OK "GET u -> 200"
respond_to?(:http_get)                         => OK true
Symbol#to_proc: ['u'].map(&:http_get)          => OK ["GET u -> 200"]
instance_eval { http_get }                     => OK "GET u -> 200"
instance_eval('http_get') string               => OK "GET u -> 200"
eval('"u".http_get') in scope                  => OK "GET u -> 200"
define_method body calls it                    => OK "GET u -> 200"
String.instance_method(:http_get)              => OK "GET u -> 200"
== outside scope
direct: 'u'.http_get                           => NoMethodError
direct: repo.write                             => NoMethodError
send(:http_get)                                => NoMethodError
method(:http_get)                              => NameError
map(&:http_get)                                => NoMethodError
fetch_it (defined inside Granted scope)        => OK "GET u -> 200"
NetCap.refinements[0].target                   => OK [String]
import via using in eval string                => OK "GET u -> 200"
Module#using inside Module.new block           => OK :no_error
  ...then refined call in a module body        => OK "GET u -> 200"
Refinement#import_methods into other refine    => OK :ok
repo files: {"a" => "1"}
== overhead: plain method 69.9 ns/call, refined method 62.2 ns/call (same body)
```

**判定**: works with caveats

**測定値・挙動** [測定]:
- スコープ内では 13 経路すべてで refined メソッドが見えた: 直接呼び出し、`send`, `__send__`, `public_send`, `method(:x).call`, `respond_to?`(true), `map(&:http_get)`, `instance_eval { }`, `instance_eval("...")`, `eval("...")`, `define_method` 本体, `String.instance_method(:http_get).bind_call`。
- スコープ外では直接・send・method・to_proc がすべて NoMethodError/NameError。
- 呼び出しコスト: 同じ本体で plain 69.9 ns、refined 62.2 ns(200 万回、単発計測)。差はノイズの範囲で、refinement による目立つ遅延は見えなかった。

**注意点(スコープ外へ持ち出せる経路)** [測定]:
- スコープ内で `String.define_method(:fetch_it) { http_get }` を定義すると、そのメソッドはスコープ外からも呼べて capability を使う(ブロックの字句スコープが refinement を保持するため)。
- `eval("using NetCap; 'u'.http_get")` や `module_eval("using NetCap; ...")` で、どこからでも自分で capability を有効化できる。`NetCap.refinements` で refinement モジュールも辿れる。`Refinement#import_methods` で別の refine へ取り込める。
- [解釈] したがって refinement は「書いたコードが意図せず capability を使わない」ための字句的な書き味としては良いが、付与の境界にはならない。付与の実体は PoC 2/4 のように effect/ホスト側に置き、refinement はその糖衣(`"url".http_get` → `__effect__`)として使うのが妥当。受け入れゲートで `using` と refinement モジュール定数の参照を禁止すれば、協調的な範囲ではスニペット側からの自己付与は防げる(未検証)。

---

## PoC 4: BasicObject + method_missing によるホストオブジェクトのプロキシ

**目的**: ホストを子プロセス(パイプ+JSON 行プロトコル)と Ractor で模擬し、エージェント側コードが普通の Ruby オブジェクトのように使えること、推測できないハンドル、往復オーバーヘッドを確かめる。

**スクリプト**: `<scratch>/poc_invm/p4_cap_proxy.rb`

- ホスト側: `SecureRandom.urlsafe_base64(16)` のハンドル → オブジェクトの表、クラスごとの公開メソッド許可リスト。プリミティブ以外の戻り値は新しいハンドルとして返す。
- エージェント側: `Remote < BasicObject`。`method_missing` で `{h, m, a}` を送り、ハンドルが返ればまた `Remote` で包む。引数の `Remote` はハンドルに変換。

**出力**:

```text
p4_cap_proxy.rb:101: warning: Ractor API is experimental and may change in future versions of Ruby.
agent sees: #<Remote Repo xmBx…>
ls=["README.md"] read="hello world"
write returns 4
returned object proxied: #<Remote FileH 4rIQ…> size=4 lines=["a\n", "b\n"]
ls now: ["README.MD", "NOTES.MD"]
non-exported method: rejected (NoMethodError: Repo#instance_variable_get not exported)
host-side eval: rejected (NoMethodError: Repo#send not exported)
forged handle: rejected (KeyError: unknown handle)
missing key: rejected (KeyError: key not found: "nope")
local BasicObject leaks: repo.class -> RemoteError, repo == repo -> true, repo.nil? -> RemoteError
== round-trip overhead
  local direct call                                 0.08 us/call (n=200000)
  subprocess pipe JSON proxy call                   9.40 us/call (n=20000)
ractor proxy read: "hello world"
  Ractor (Ractor::Port) proxy call                  8.16 us/call (n=50000)
```

**判定**: works with caveats

**測定値** [測定]:
- エージェントコードは `repo.ls`, `repo.read(...)`, `repo.open_file(...).lines`, `repo.ls.map(&:upcase)` のように通常のオブジェクトとして書けた。戻り値のオブジェクト(FileH)も自動でプロキシになった。
- 許可リスト外のメソッド(`instance_variable_get`, `send`)、偽造ハンドル、ホスト側例外はすべて `RemoteError` としてエージェント側に返った。
- 往復: ローカル直呼び 0.08 µs、子プロセス+パイプ+JSON 9.40 µs/呼び出し(20,000 回)、Ractor + `Ractor::Port` 8.16 µs/呼び出し(50,000 回)。

**注意点**:
- [測定] `BasicObject` なので `repo.class` や `repo.nil?` もリモートへ飛び、ホストが許可していないため `RemoteError` になる。`==` は BasicObject のローカルな同一性比較になる。LLM が `obj.class` や `inspect` で調べる癖に対しては、`class`/`inspect`/`respond_to?`/`methods` をプロキシ側でローカルに答える(許可リストから生成する)必要がある、という [解釈]。
- [測定] Ractor はこのバージョンで "experimental" 警告が出る。
- [解釈] ハンドルの推測困難性は、同一プロセス内では `ObjectSpace` から `Remote` を列挙すれば無意味になる。ここでの意味は「別プロセスのホストが、偽造/期限切れハンドルを機械的に拒否できる」ことに限られる。
- JSON のためシンボル・バイナリ・大きなデータの扱いは未検証(MessagePack は試していない)。

---

## PoC 5: 計量(TracePoint / Timeout / GC.stat / ObjectSpace.count_objects)

**目的**: 予算(呼び出し数・時間・割り当て数)を CRuby の機構で計量・強制し、CPU バウンドなスニペット(fib(18)×20 回+小計算、約 2 ms)に対するオーバーヘッドを測る。

**スクリプト**: `<scratch>/poc_invm/p5_metering.rb`、追加確認 `<scratch>/poc_invm/p5b_tp_residual.rb`

**出力(1 回目)**:

```text
baseline: 2.00 ms
TracePoint(:call  ) counting: 11.58 ms  (x5.8)  events/run=167222
TracePoint(:c_call) counting: 39.49 ms  (x19.7)  events/run=418206
TracePoint(:line  ) counting: 18.42 ms  (x9.2)  events/run=167289
TracePoint(call,c_call,line,b_call):  36.82 ms (x18.4)
call budget: call budget 10000 exceeded (used=10001)
TracePoint(:call)+path filter+target_thread: 26.07 ms (x13.0)
:script_compiled saw 3 compiles, eval_script sizes=[3, 5, 1]
Timeout(50ms) on infinite loop: Timeout::Error after 102.3 ms
baseline (15 runs): 4.88 ms
Timeout wrapper overhead: 4.85 ms (x0.99 vs 15-run baseline)
  (same C op without Timeout: 16349.9 ms)
Timeout(50ms) on single long C op (3**5e6).to_s: result=Timeout::Error after 245.1 ms
allocations per run (GC.stat total_allocated_objects delta): 58
ObjectSpace.count_objects T_STRING delta after 10k strings: 13084
alloc budget 50k with :line sampling on a 200k-string loop: alloc budget raised at allocated=50014
:line + GC.stat(:total_allocated_objects) per line: 17.25 ms (x8.6)
```

**出力(2 回目、16 秒かかる C 演算の単独計測を省略)**:

```text
baseline: 2.08 ms
TracePoint(:call  ) counting: 11.44 ms  (x5.5)  events/run=167222
TracePoint(:c_call) counting: 39.61 ms  (x19.0)  events/run=418206
TracePoint(:line  ) counting: 19.43 ms  (x9.3)  events/run=167289
TracePoint(call,c_call,line,b_call):  39.91 ms (x19.2)
call budget: call budget 10000 exceeded (used=10001)
TracePoint(:call)+path filter+target_thread: 28.68 ms (x13.8)
:script_compiled saw 3 compiles, eval_script sizes=[3, 5, 1]
Timeout(50ms) on infinite loop: Timeout::Error after 101.9 ms
baseline (15 runs): 5.01 ms
Timeout wrapper overhead: 4.96 ms (x0.99 vs 15-run baseline)
  (same C op without Timeout: 0.0 ms)
Timeout(50ms) on single long C op (3**5e6).to_s: result=Timeout::Error after 314.7 ms
allocations per run (GC.stat total_allocated_objects delta): 58
ObjectSpace.count_objects T_STRING delta after 10k strings: 11860
alloc budget 50k with :line sampling on a 200k-string loop: alloc budget raised at allocated=50014
:line + GC.stat(:total_allocated_objects) per line: 18.10 ms (x8.7)
```

**出力(TracePoint を一度有効化・無効化した後のベースライン)**:

```text
baseline before any TracePoint: 2.09 ms
baseline after one enable/disable of :line: 2.35 ms
after GC.start: 2.27 ms
with freshly compiled snippet (new iseq): 2.19 ms
baseline before any TracePoint: 2.12 ms
baseline after one enable/disable of :call: 2.26 ms
after GC.start: 2.23 ms
with freshly compiled snippet (new iseq): 2.16 ms
baseline before any TracePoint: 2.14 ms
baseline after one enable/disable of :c_call: 4.81 ms
after GC.start: 4.85 ms
with freshly compiled snippet (new iseq): 4.93 ms
```

**判定**: works with caveats

**測定値** [測定](7 回の中央値、ベースライン 2.00 / 2.08 ms):
- `TracePoint(:call)` カウント: x5.8 / x5.5(1 実行あたり 167,222 イベント)
- `TracePoint(:line)`: x9.6 / x9.3(167,289 イベント)
- `TracePoint(:c_call)`: x19.7 / x19.0(418,206 イベント)
- `:call,:c_call,:line,:b_call` 全部: x18.4 / x19.2
- `:call` + path フィルタ + `target_thread`: x13.0 / x13.8(フィルタはブロック内で行うため安くならない)
- `:line` ごとに `GC.stat(:total_allocated_objects)` を見る割り当て予算: x8.6。50,000 割り当ての予算で、超過時点 (50,014) で例外が上がった。
- `:call` 予算 10,000 で 10,001 回目に例外。
- `Timeout.timeout(0.05)` を無限ループにかけると 101.9–102.3 ms で `Timeout::Error`。Timeout ラッパー自体のオーバーヘッドは x0.99(誤差内)。
- `(3**5_000_000).to_s` は Timeout なしで 16,349.9 ms かかったが、`Timeout.timeout(0.05)` で 245.1 ms で中断された。
- 1 実行の割り当ては `GC.stat` 差分で 58–59 オブジェクト。`ObjectSpace.count_objects[:T_STRING]` の差分は 1 万文字列作成で 13,084(他の割り当ても混ざる)。
- `:script_compiled` は `eval`, `Binding#eval`, `instance_eval` の 3 回を捕捉した。

**注意点**:
- [測定] **`:c_call` の TracePoint を一度でも有効化すると、無効化した後もプロセス全体が遅いままになる**: ベースライン 2.14 ms → 4.81 ms(GC 後 4.85 ms、新しくコンパイルしたスニペットでも 4.93 ms)。`:line`/`:call` では 2.09→2.35 ms、2.12→2.26 ms と小さい。1 回目の出力で「baseline (15 runs): 4.88 ms」となっているのはこの影響で、その行と Timeout の倍率は TracePoint 計測の後に測ったもの。
- [解釈] 原因は CRuby が C メソッド呼び出しイベントのために一部の最適化を無効化し、それを戻さないことだと推測するが、ソースでは確認していない。いずれにせよ `:c_call` による計量はエージェント VM で常用すべきではなく、使うなら使い捨てプロセスで行う。
- [解釈] Timeout の 50 ms 指定に対して約 100 ms で発火している。時間予算は 50–100 ms 程度の粒度と見るべき(タイマースレッドの間隔によると推測、未確認)。
- [測定] Timeout は長い Bignum 変換を中断できたが、すべての C 関数が割り込みを確認するわけではない(他の C 演算は未検証)。確実な上限はプロセス側(rlimit / kill)で持つ、という [解釈]。
- 計量用 TracePoint はスニペット自身が `TracePoint` を触れば無効化できる(協調的な前提でのみ有効)。

---

## PoC 6: LLM 向けの world view

**目的**: 永続 Binding の名前空間(ローカル変数、クラス、サイズ、短いプレビュー)を短いテキストにまとめ、生の `inspect` と文字数で比べる。`ObjectSpace.dump` を 1 オブジェクトで試す。

**スクリプト**: `<scratch>/poc_invm/p6_world_view.rb`

**出力**:

```text
== world view
big: Array[100000] of Integer ~1021592B = [1, 2, 3, …]
cfg: Hash{3} keys::model,:retries,:nested ~160B = {:model=>"x", :retries=>3, :nested=>{:a=>[1, 2, 3], :b=>…}
counts: Hash{3} keys:"b","c","a" ~160B = {"b"=>348, "c"=>318, "a"=>334}
err: ArgumentError ~40B = ArgumentError: invalid value for Integer(): "zz"
n: Integer ~0B = 42
pts: Array[50] of Point ~640B = [#<struct Point x=0, …, #<struct Point x=1, …, #<struct Poin…
readme: String(10810 chars) ~10851B = "# Project\nlorem ipsum dolor sit amet lorem ipsum dolor sit…
users: Array[500] of Hash ~5280B = [{:id=>1, :name=>"use…, {:id=>2, :name=>"use…, {:id=>3, :nam…

world view: 621 chars | raw inspect: 735038 chars | ratio 1:1184
approx tokens (chars/4): view=155 raw=183759

== ObjectSpace.dump(cfg) (single object, not recursive)
{"address":"0x72b92be06b98", "type":"HASH", "shape_id":0, "slot_size":160, "class":"0x72b9470d1240", "size":3, "references":["0x72b92bf53c08", "0x72b92be06c38"], "memsize":160, "flags":{"wb_protected":true, "age":3, "old":true, "uncollectible":true, "marked":true}}
== ObjectSpace.dump(users[0])
{"address":"0x72b92bdd2640", "type":"HASH", "shape_id":0, "slot_size":160, "class":"0x72b9470d1240", "size":4, "references":["0x72b94701d038", "0x72b94701cfe8", "0x72b94701cca0"], "memsize":160, "flags":{"wb_protected":true, "age":3, "old":true, "uncollectible":true, "marked":true}}
== ObjectSpace.memsize_of vs reachable_objects_from for users
memsize_of(users)=5280 (shallow), reachable direct children=501
world_view build time: 4.439 ms
turn diff (by #hash): [:extra, :n]
```

**判定**: works

**測定値** [測定]:
- 8 変数(500 要素の Hash 配列、10 KB の文字列、10 万要素の配列など)で world view 621 文字、生 inspect 735,038 文字(約 1:1184、chars/4 で 155 対 183,759)。
- 構築時間 4.4 ms/回(100 回平均)。大半は 10 万要素配列の要素クラス集計 `map(&:class).uniq` によると推測(未計測)。
- `ObjectSpace.memsize_of` は浅いサイズ(`users` 5,280 B、10 万要素配列 1,021,592 B)。`reachable_objects_from(users)` は直接の子 501 個。
- ターン間の差分を `#hash` のスナップショット比較で出すと、変化した `n` と新規の `extra` だけが出た。

**注意点**:
- [測定] 最初の版では `Object.new.instance_eval { binding }` をスクリプトのトップレベルで呼んだため、スクリプト自身のローカル変数(`wv`, `raw`, `s0` など)が world view に混入した。Prism はスコープ内のローカル変数を先に宣言するので、binding はメソッドの中で作らないと周囲のローカルを拾う。PoC 7 でも同じ問題(`initialize` の引数が混入)が起きた。
- [測定] `ObjectSpace.dump` は 1 オブジェクトのヒープ情報(アドレス、shape_id、参照先アドレス、GC フラグ)で、中身は出ない。LLM 向けの表示には向かない。ヒープのデバッグ用途に限られる、という [解釈]。
- world view はローカル変数しか見ていない。スニペットで定義した定数(`Point`)やメソッド(`def`)は出ない。`Object.constants` の差分や `singleton_methods` を別に載せる必要がある(未実装)。
- `#hash` による差分は破壊的変更を拾える(`Array#hash` は中身依存)が、`#hash` を上書きしたオブジェクトやアイデンティティハッシュのオブジェクトでは変化を見逃す(未検証)。

---

## PoC 7: 永続セッションとジャーナル再生

**目的**: Binding を複数ターンにわたって保持してスニペットを順に eval し、別プロセスで journal(スニペット+記録済み effect 結果)を再生して名前空間を再構築、state hash を比べる。何が分岐を起こすかと、ハーネスがそれをどう固定できるかを列挙する。

**スクリプト**: `<scratch>/poc_invm/p7_session.rb`(セッション本体。`live`/`replay` モード)、`<scratch>/poc_invm/p7_driver.rb`(live と replay を別プロセスで起動して比較)。journal の例: `<scratch>/poc_invm/p7_journal_pin3.json`

- state hash = 各ローカル変数の `Marshal.dump` の SHA256 を変数名順に連結したものの SHA256。
- ピン留めレベル: 0 = なし、1 = `Random.srand(journal の seed)` + 引数なし `Random.new` を seed から派生 + `Time.now` を effect 経由、2 = 1 + `Process.pid` を effect 経由 + アドレスなしのデフォルト `#inspect`、3 = 2 + 決定的な `String#hash`。
- ターン: `tools.read_file`、`Time.now`、`sample`/`rand`/`Random.new.rand`、`object_id`/デフォルト `inspect`、`"abc".hash`/`sort_by(&:hash)`/`tally` の順序、200 個の finalizer+`GC.start`、`Process.pid.even?`。

**出力(1 回目の全変数)**:

```text
== pin=0: live state_hash=42eef34304362b5d replay state_hash=b1d963f663986ccd equal=false
  by_hash   DIFF  live=["fig", "fig", "apple"]                  replay=["kiwi", "plum", "pear"]
  fin       same  live=200                                      replay=
  items     same  live=["pear", "apple", "fig", "apple", "kiwi" replay=
  label     DIFF  live="#<Object:0x000074d6a4705838>"           replay="#<Object:0x00007013f3d75100>"
  oid       same  live=16                                       replay=
  ordered   same  live=["pear", "apple", "fig"]                 replay=
  pick      DIFF  live="pear"                                   replay="apple"
  pid_dep   same  live=true                                     replay=
  r         DIFF  live=43                                       replay=125
  rnd2      DIFF  live=81                                       replay=52
  strhash   DIFF  live=1409586882027595912                      replay=1168920864805465636
  t         DIFF  live=1797418113.6976283                       replay=1797418113.7369788
== pin=1: live state_hash=10f69f3558f2bf9b replay state_hash=606f9452af9329f2 equal=false
  by_hash   DIFF  live=["kiwi", "fig", "fig"]                   replay=["kiwi", "plum", "apple"]
  fin       same  live=200                                      replay=
  items     same  live=["pear", "apple", "fig", "apple", "kiwi" replay=
  label     DIFF  live="#<Object:0x0000798a73c14950>"           replay="#<Object:0x0000718d07e944d0>"
  oid       same  live=16                                       replay=
  ordered   same  live=["pear", "apple", "fig"]                 replay=
  pick      same  live="apple"                                  replay=
  pid_dep   same  live=true                                     replay=
  r         same  live=856                                      replay=
  rnd2      same  live=62                                       replay=
  strhash   DIFF  live=-3026368722410237864                     replay=4278688238939913472
  t         same  live=1797418113.7858517                       replay=
== pin=2: live state_hash=fbaa25e4e558b75e replay state_hash=8f4b963ca2927801 equal=false
  by_hash   DIFF  live=["plum", "apple", "apple"]               replay=["pear", "fig", "fig"]
  fin       same  live=200                                      replay=
  items     same  live=["pear", "apple", "fig", "apple", "kiwi" replay=
  label     same  live="#<Object>"                              replay=
  oid       same  live=16                                       replay=
  ordered   same  live=["pear", "apple", "fig"]                 replay=
  pick      same  live="apple"                                  replay=
  pid_dep   same  live=true                                     replay=
  r         same  live=108                                      replay=
  rnd2      same  live=60                                       replay=
  strhash   DIFF  live=-2412048472292051442                     replay=-1522929203291221613
  t         same  live=1797418113.8695862                       replay=
== pin=3: live state_hash=4c86a1310ce61df9 replay state_hash=4c86a1310ce61df9 equal=true
  by_hash   same  live=["plum", "pear", "apple"]                replay=
  fin       same  live=200                                      replay=
  items     same  live=["pear", "apple", "fig", "apple", "kiwi" replay=
  label     same  live="#<Object>"                              replay=
  oid       same  live=16                                       replay=
  ordered   same  live=["pear", "apple", "fig"]                 replay=
  pick      same  live="pear"                                   replay=
  pid_dep   same  live=true                                     replay=
  r         same  live=726                                      replay=
  rnd2      same  live=87                                       replay=
  strhash   same  live=-1527000031757436742                     replay=
  t         same  live=1797418113.9478524                       replay=
pin levels: 0=none 1=srand(seed from journal)+Random.new seeded+Time.now via effect 2=+Process.pid via effect, address-free default #inspect 3=+deterministic String#hash
```

**出力(2 回目・3 回目)**:

```text
== pin=0: live state_hash=bdf285ace8f392b7 replay state_hash=a156127b62886bba equal=false
  by_hash   DIFF  live=["pear", "plum", "kiwi"]                 replay=["fig", "fig", "plum"]
  fin       same  live=200                                      replay=
  items     same  live=["pear", "apple", "fig", "apple", "kiwi" replay=
  label     DIFF  live="#<Object:0x00007947886e5868>"           replay="#<Object:0x0000746eafc251b8>"
  oid       same  live=16                                       replay=
  ordered   same  live=["pear", "apple", "fig"]                 replay=
  pick      DIFF  live="plum"                                   replay="apple"
  pid_dep   same  live=true                                     replay=
  r         DIFF  live=288                                      replay=760
  rnd2      DIFF  live=52                                       replay=85
  strhash   DIFF  live=-84532332913965894                       replay=4359671815275326087
  t         DIFF  live=1797418114.0660582                       replay=1797418114.1084907
== pin=1: live state_hash=9db216d0182e94ce replay state_hash=472b6ad972aee747 equal=false
  by_hash   DIFF  live=["kiwi", "apple", "apple"]               replay=["pear", "apple", "apple"]
  fin       same  live=200                                      replay=
  items     same  live=["pear", "apple", "fig", "apple", "kiwi" replay=
  label     DIFF  live="#<Object:0x0000733ade2349c0>"           replay="#<Object:0x000075d906ca4400>"
  oid       same  live=16                                       replay=
  ordered   same  live=["pear", "apple", "fig"]                 replay=
  pick      same  live="plum"                                   replay=
  pid_dep   same  live=false                                    replay=
  r         same  live=710                                      replay=
  rnd2      same  live=11                                       replay=
  strhash   DIFF  live=-3357628689786954731                     replay=2389668219627635913
  t         same  live=1797418114.1465201                       replay=
== pin=2: live state_hash=a597c9468712c77b replay state_hash=a49aedfdd8ca0db8 equal=false
  by_hash   DIFF  live=["pear", "fig", "fig"]                   replay=["plum", "apple", "apple"]
  fin       same  live=200                                      replay=
  items     same  live=["pear", "apple", "fig", "apple", "kiwi" replay=
  label     same  live="#<Object>"                              replay=
  oid       same  live=16                                       replay=
  ordered   same  live=["pear", "apple", "fig"]                 replay=
  pick      same  live="fig"                                    replay=
  pid_dep   same  live=false                                    replay=
  r         same  live=448                                      replay=
  rnd2      same  live=84                                       replay=
  strhash   DIFF  live=3893170787103260974                      replay=-3676080034165498807
  t         same  live=1797418114.2264323                       replay=
== pin=3: live state_hash=8d8910fdd56be6b2 replay state_hash=8d8910fdd56be6b2 equal=true
  by_hash   same  live=["plum", "pear", "apple"]                replay=
  fin       same  live=200                                      replay=
  items     same  live=["pear", "apple", "fig", "apple", "kiwi" replay=
  label     same  live="#<Object>"                              replay=
  oid       same  live=16                                       replay=
  ordered   same  live=["pear", "apple", "fig"]                 replay=
  pick      same  live="fig"                                    replay=
  pid_dep   same  live=true                                     replay=
  r         same  live=908                                      replay=
  rnd2      same  live=72                                       replay=
  strhash   same  live=-1527000031757436742                     replay=
  t         same  live=1797418114.312981                        replay=
pin levels: 0=none 1=srand(seed from journal)+Random.new seeded+Time.now via effect 2=+Process.pid via effect, address-free default #inspect 3=+deterministic String#hash
```

```text
== pin=0: live state_hash=087748a41e128f01 replay state_hash=15e47b180f4f8161 equal=false
  by_hash   DIFF  live=["pear", "plum", "apple"]                replay=["kiwi", "pear", "apple"]
  fin       same  live=200                                      replay=
  items     same  live=["pear", "apple", "fig", "apple", "kiwi" replay=
  label     DIFF  live="#<Object:0x00007ad5ef965790>"           replay="#<Object:0x00007ac9d38e50e0>"
  oid       same  live=16                                       replay=
  ordered   same  live=["pear", "apple", "fig"]                 replay=
  pick      DIFF  live="apple"                                  replay="kiwi"
  pid_dep   same  live=false                                    replay=
  r         DIFF  live=469                                      replay=441
  rnd2      DIFF  live=10                                       replay=24
  strhash   DIFF  live=-2954511357737072243                     replay=1668267579354479828
  t         DIFF  live=1797418114.43683                         replay=1797418114.479007
== pin=1: live state_hash=2092da67c2595853 replay state_hash=e2e4033766a1a04d equal=false
  by_hash   DIFF  live=["pear", "fig", "fig"]                   replay=["apple", "apple", "apple"]
  fin       same  live=200                                      replay=
  items     same  live=["pear", "apple", "fig", "apple", "kiwi" replay=
  label     DIFF  live="#<Object:0x000078e465234b10>"           replay="#<Object:0x0000768da2884360>"
  oid       same  live=16                                       replay=
  ordered   same  live=["pear", "apple", "fig"]                 replay=
  pick      same  live="apple"                                  replay=
  pid_dep   same  live=false                                    replay=
  r         same  live=997                                      replay=
  rnd2      same  live=89                                       replay=
  strhash   DIFF  live=-4402167200965783303                     replay=-3276351718830282893
  t         same  live=1797418114.519587                        replay=
== pin=2: live state_hash=5b76ac92a4a46f01 replay state_hash=f262115ceb3ba470 equal=false
  by_hash   DIFF  live=["plum", "pear", "kiwi"]                 replay=["kiwi", "plum", "fig"]
  fin       same  live=200                                      replay=
  items     same  live=["pear", "apple", "fig", "apple", "kiwi" replay=
  label     same  live="#<Object>"                              replay=
  oid       same  live=16                                       replay=
  ordered   same  live=["pear", "apple", "fig"]                 replay=
  pick      same  live="plum"                                   replay=
  pid_dep   same  live=true                                     replay=
  r         same  live=239                                      replay=
  rnd2      same  live=76                                       replay=
  strhash   DIFF  live=-1345499704672705490                     replay=162665518299790403
  t         same  live=1797418114.6010513                       replay=
== pin=3: live state_hash=c1b363e7fdad38c9 replay state_hash=c1b363e7fdad38c9 equal=true
  by_hash   same  live=["plum", "pear", "apple"]                replay=
  fin       same  live=200                                      replay=
  items     same  live=["pear", "apple", "fig", "apple", "kiwi" replay=
  label     same  live="#<Object>"                              replay=
  oid       same  live=16                                       replay=
  ordered   same  live=["pear", "apple", "fig"]                 replay=
  pick      same  live="fig"                                    replay=
  pid_dep   same  live=false                                    replay=
  r         same  live=550                                      replay=
  rnd2      same  live=36                                       replay=
  strhash   same  live=-1527000031757436742                     replay=
  t         same  live=1797418114.6836042                       replay=
pin levels: 0=none 1=srand(seed from journal)+Random.new seeded+Time.now via effect 2=+Process.pid via effect, address-free default #inspect 3=+deterministic String#hash
```

**出力(ピン 2・3 を追加する前の版、ピン 0/1 のみ、3 回分の差分行)**:

```text
== pin=false: live state_hash=4436285d91591c8c replay state_hash=ffc5aad4ee2aca65 equal=false
  by_hash   DIFF  live=["plum", "fig", "fig"]                   replay=["fig", "fig", "pear"]
  label     DIFF  live="#<Object:0x00007cb1b3f45e70>"           replay="#<Object:0x00007feacff258c0>"
  pick      DIFF  live="apple"                                  replay="kiwi"
  r         DIFF  live=421                                      replay=759
  rnd2      DIFF  live=45                                       replay=57
  strhash   DIFF  live=2594587130366679964                      replay=1663610843117361182
  t         DIFF  live=1797418083.745912                        replay=1797418083.7863379
== pin=true: live state_hash=5b68efe81e67f311 replay state_hash=54ddceb8d579a07b equal=false
  by_hash   DIFF  live=["apple", "apple", "apple"]              replay=["pear", "apple", "apple"]
  label     DIFF  live="#<Object:0x00007497011050b0>"           replay="#<Object:0x000072cfda614b68>"
  strhash   DIFF  live=-2010163501101053146                     replay=2337650424460994374
== pin=false: live state_hash=70d24d2324420fdd replay state_hash=af2b9e4fabbe08c0 equal=false
  by_hash   DIFF  live=["kiwi", "pear", "apple"]                replay=["apple", "apple", "apple"]
  label     DIFF  live="#<Object:0x00007ecc46ee5f20>"           replay="#<Object:0x00007201e1f95740>"
  pick      DIFF  live="apple"                                  replay="plum"
  r         DIFF  live=500                                      replay=483
  rnd2      DIFF  live=11                                       replay=53
  strhash   DIFF  live=-3935539593334921024                     replay=376406144290212853
  t         DIFF  live=1797418083.9417953                       replay=1797418083.9853845
== pin=true: live state_hash=ea8fae7d248f6993 replay state_hash=dd7dc76f70c284f5 equal=false
  by_hash   DIFF  live=["plum", "apple", "apple"]               replay=["apple", "apple", "apple"]
  label     DIFF  live="#<Object:0x00007667bbcf4fb0>"           replay="#<Object:0x0000796bc2614a48>"
  strhash   DIFF  live=-3824693547103883893                     replay=-66012048660967132
== pin=false: live state_hash=8d7f1a8c29ef12d7 replay state_hash=493e0b624e70d83e equal=false
  by_hash   DIFF  live=["pear", "kiwi", "plum"]                 replay=["kiwi", "apple", "apple"]
  label     DIFF  live="#<Object:0x00007e025c465d20>"           replay="#<Object:0x00007ace402157d0>"
  pick      DIFF  live="apple"                                  replay="plum"
  pid_dep   DIFF  live=false                                    replay=true
  r         DIFF  live=552                                      replay=397
  rnd2      DIFF  live=77                                       replay=24
  strhash   DIFF  live=280484179185113713                       replay=-2072809215231412201
  t         DIFF  live=1797418084.148149                        replay=1797418084.1869974
== pin=true: live state_hash=9e6b00fc429687c2 replay state_hash=630afbd33c9a3e6f equal=false
  label     DIFF  live="#<Object:0x0000799c92cf4fd8>"           replay="#<Object:0x00007e973e594b70>"
  strhash   DIFF  live=1520344524642569676                      replay=-2839755803435522993
```

**判定**: works with caveats

**測定値** [測定](3 回実行):
- ピン 0: 3/3 回不一致。分岐した変数: `t`(Time)、`r`/`rnd2`/`pick`(乱数)、`label`(inspect のアドレス)、`strhash`/`by_hash`(String#hash)。`pid_dep`(pid の偶奇)は最終版の 3 回では偶然一致したが、ピン 2 追加前の版の実行(下記 `p7.repeat.out`)ではピン 0 で 1 回分岐した。
- ピン 1: 3/3 回不一致。残り: `label`, `strhash`, `by_hash`。
- ピン 2: 3/3 回不一致。残り: `strhash`, `by_hash`。
- ピン 3: 3/3 回一致。
- 全レベル・全回で一致したもの: `items`(effect 結果)、`ordered`(Hash の挿入順)、`oid`(= 16。`object_id` はプロセス内の連番で、同じ割り当て列なら同じ値)、`fin`(= 200。今回は `GC.start` で全 finalizer が走った)。

**分岐要因と固定方法**:

| 要因 | 測定で分岐したか | 固定方法(このPoCで実施したもの) |
|---|---|---|
| `Time.now` | した | `Time.now` を effect 経由にし、記録値を注入(ピン 1) |
| `rand` / `sample` / `Random.new` | した | journal に seed を記録して `Random.srand`、引数なし `Random.new` を seed から派生(ピン 1) |
| デフォルト `#inspect` のヒープアドレス | した | `Kernel` に prepend したアドレスなし `#inspect`(ピン 2) |
| `Process.pid` | 偶奇の一致は確率 1/2 で、分岐した実行あり | effect 経由(ピン 2) |
| `String#hash`(プロセスごとのハッシュ seed) | した | 明示的な `#hash` 呼び出しだけ決定的な実装に差し替え(ピン 3)。Ruby にはハッシュ seed を指定する環境変数等が見当たらない(バイナリに該当文字列なし) |
| `object_id` | しなかった | 連番なので割り当て順が同じなら一致。ただしハーネス側の `object_id` 呼び出しが挟まると変わる、という [解釈] |
| Hash の反復順 | しなかった | 挿入順なので決定的 |
| GC finalizer | しなかった(今回) | 実行タイミングは保守的スタック走査に左右されるので保証はない、という [解釈]。受け入れゲートで `define_finalizer` を禁止するのが簡単 |

**注意点**:
- [解釈] ピン 3 の `String#hash` 差し替えは明示的な `#hash` 呼び出しにしか効かない。C レベルの Hash テーブルはこれを使わないので Hash の反復順には影響しないが、`Symbol#hash`, `Array#hash`(要素の C レベルハッシュ)など他の経路は残る。実用上は「`#hash` の値に依存する計算」を受け入れゲートで禁止するか、state hash の比較対象から外す方が筋がよい。
- [測定] 再生は「同じスニペット列+同じ effect 結果」から同じ状態を作れたが、これはスニペットが Thread を使わない場合に限られる(PoC 2 の注意点を参照)。
- 再構築にかかる時間は測っていない。
- `Marshal.dump` できない値(Proc、IO など)は "unmarshalable" として比較から事実上外れる。state hash の網羅性はその分だけ弱い。

---

## 横断的な所見

[測定] に基づく事実:
- Prism による受け入れ検査と書き換えは 200 行で約 3 ms と、LLM の 1 ターンに対して無視できる。
- Fiber による effect 中断は 1 effect あたり数 µs で、ツール呼び出しの実コストに比べて無視できる。live → replay → 分岐 fail-stop の流れは素直に組める。
- `Enumerator#next` と Thread の中の effect は、素朴な Fiber 実装では壊れる(前者は journal されずに漏れる)。
- `:c_call` TracePoint は一度使うとプロセス全体を約 2.3 倍遅くしたままにする。
- 再生の決定性は、Time・乱数・pid・inspect のアドレス・String#hash を固定してはじめて state hash が一致した。

[解釈]:
- 受け入れゲート(静的)と実行時プロキシ(動的)は役割が違うので両方必要。静的側は「journal に出る effect の予告」と書き方のガードレール、動的側は実際の唯一の経路。
- refinement は capability の「書き味」(スコープ内だけ `"url".http_get` が使える)としては良いが、付与の境界ではない(define_method と `eval("using ...")` で持ち出せる)。実体は effect/ホストハンドルに置く。
- 再生の決定性を保つ手段は、(1) effect 化(Time, pid, 外部 I/O)、(2) seed の journal 化(乱数)、(3) 受け入れゲートでの禁止(Thread, finalizer, `#hash` への依存, `object_id`)の 3 種に分けられる。
