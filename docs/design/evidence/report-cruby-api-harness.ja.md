# CRuby はハーネスになれる、境界の外は一つだけ

結論から書く。**CRuby そのものを LLM Agent Harness にすることはできる。ただし CRuby の機構が担えるのは協調的なハーネス機能だけで、強制(認可・秘密の保持・journal の正本・打ち切り)は担えない。** 制約は実験で一つに確定した。信頼されないコードを同じ VM で動かすと、`Ruby::Box.main.eval` でホストのポリシー判定を false から true に書き換えられ、`ObjectSpace.each_object` で秘密の値を読み出せ、監査用の TracePoint も無効化できた【実測: Ruby 4.0.7, `RUBY_BOX=1`】。したがって境界の外に置くのは**最小の信頼コア**だけにする。信頼コアの中身は、ポリシー、秘密、journal、正規化ハッシュ、スナップショットの保管、LLM ループである。この信頼コア自体も CRuby で書ける。それ以外のハーネス機能は、すべてエージェント側の CRuby の中に置き、Fiber、refinements、Prism、Binding、GC.stat、ISeq などを協調的な道具として使う。実測では、受け入れ検査は 200 行で約 3 ms、effect 1 回の中断は 2.78 µs、world view は生の inspect の 1/1184 の文字数に収まった【実測: Ruby 4.0.7】。ruby.wasm では、長寿命セッション、時計と乱数の差し替えによる `String#hash` を含む完全な決定化、線形メモリのスナップショット(生データ 320 MiB、gzip 後 9.2 MiB、別プロセスへの復元 147〜151 ms)が動いた【実測: ruby.wasm 2.10.1 / Node v26.14.0】。境界の第一候補は、Node 上の ruby.wasm と allowlist 化したブリッジの組み合わせである。ただし既定の JS ブリッジのままではホストの全権限に脱出でき、Node には fuel がない。決定的な打ち切りが要るなら wasmtime を使うことになるが、その場合はツール呼び出しの経路を自作する必要があり、これは未検証である。前回の報告は「Ruby 固有の貢献は DSL の書き味だけ」と結論したが、本報告はこれを改める。色付き関数にならない Fiber による中断と、字句スコープの API 方言は、Python と JS にない実質的な利点である。一方、作用の監査フック(PEP 578)とプロセス内の capability 規律(SES)では、Python と JS のほうが上である。

証拠の凡例は次のとおり。【実測】は PoC ノートの実行結果で、版を併記する。ネイティブ側の PoC は `ruby 4.0.7 +PRISM [x86_64-linux]`(Prism 1.9.0)で、wasm 側の PoC は `@ruby/4.0-wasm-wasi` 2.10.1(ゲスト内の `RUBY_VERSION` は 4.0.0)、Node v26.14.0、wasmtime CLI 48.0.11、wasmtime-py 51.0.0 で行った。数値はどれも 1 台のマシンでの単発、または数回の計測で、ばらつきの統計はとっていない。【ソース・ドキュメント】は一次資料の記述、【推論】は筆者の判断である。PoC の出典は [poc_invm.md](<poc_invm.md>)、[poc_wasm.md](<poc_wasm.md>)、[api_inventory.md](<api_inventory.md>)、[poc_results.md](<poc_box_escape.md>) である。

## 同じ VM に境界はない。だから外に出すのは最小の信頼コアだけ

本報告は、ChatGPT の設計にあった「VM 内部機構 → 認知機能」という対応表からは出発しない。ハーネスがすべき仕事から出発する。仕事は、コードの受け入れ、作用の捕捉と承認、権限の付与、予算と打ち切り、観測、LLM に見せる世界の要約、記録と再生、永続化、スキルの管理、の順に並べられる。そのうえで、仕事ごとに「CRuby のどの機構で実現できるか」「強制が要るか」を問う。

強制の要否を決める制約は、実験で一つに確定している。Box の中のコードが `Ruby::Box.main.eval("class Policy; def self.allow?(x) = true; end")` を実行すると、ホスト側の `Policy.allow?(1)` は false から true に変わった。Box の中から `ObjectSpace.each_object` でホストのオブジェクトを探し、`@secret` の値 `"API_KEY_123"` を読み出せた。`ObjectSpace.each_object(TracePoint).each(&:disable)` を実行すると、それ以後の呼び出しは記録されなかった【実測: Ruby 4.0.7, `RUBY_BOX=1`】([poc_results.md](<poc_box_escape.md>))。この結果は一次資料の記述とも合う。コア開発者は「Ruby::Box is not built for security」と書いている【ソース・ドキュメント】([digest](https://dev.to/ko1/rubybox-digest-introduction-ruby-400-new-feature-3bch))。Box の文書にも、セキュリティについての保証は一行もない【ソース・ドキュメント】([Ruby::Box docs](https://docs.ruby-lang.org/en/4.0/Ruby/Box.html))。さらに、proxy で `File` を隠しても `ObjectSpace.each_object(Class)` から実体に届く【実測: Ruby 4.0.7】。refinement で付与した capability も、`define_method` や `eval("using NetCap; ...")` でスコープの外へ持ち出せた【実測: Ruby 4.0.7】。

ここから導ける結論は一つである。**秘密、ポリシーの判定、journal の正本、打ち切りの決定は、ゲストのヒープに置いてはならない。** 逆に言えば、それ以外のハーネス機能はゲストの中に置いてよい。ゲストの中の機構は、LLM が誤って踏み外さないためのガードレール、観測、書き味として働けば足り、破られても安全性は損なわれないからである【推論】。信頼コアは小さくするほど検証しやすい。このコアも CRuby で書ける。コアが扱うのは、自分で書いたコードと、ゲストから受け取るデータだけだからである。むしろ CRuby で書く利点がある。journal に載せるスニペットの正規化ハッシュは、ゲストが計算した値を信用できないので、コアで Prism を使って計算し直す必要がある。コアが同じ CRuby・同じ Prism であれば、ゲストの parse と意味がずれない【推論】。ゲストから受け取るデータは JSON に限り、`Marshal.load` は使わない。Marshal の load は任意のクラスをインスタンス化するからである【推論】(api_inventory (10))。

## 機能から出発すると、強制は境界の外に、書き味は内側に分かれる

下の表は、ハーネスの機能ごとに、使う CRuby の機構、置き場所、PoC の判定と数値、注意点を並べたものである。置き場所は 3 つに分けた。**コア**は信頼コア(ネイティブ CRuby プロセス)、**ホスト**は wasm の埋め込み側(Node または wasmtime。コアと同じく信頼される側)、**ゲスト**はエージェント側の CRuby(ruby.wasm)である。数値は、明記したもの以外はネイティブの Ruby 4.0.7 での値で、ruby.wasm の中では測っていない。

| ハーネス機能 | CRuby の機構 | 置き場所 | PoC の判定と数値【実測】 | 注意点 |
|---|---|---|---|---|
| コードの受け入れ(parse、lint、構造化された構文エラー) | `Prism.parse(src, scopes: [binding.local_variables])`、`Prism::Visitor` とパターンマッチ、`compile_prism` に疑似ファイル名を付ける | ゲスト(LLM への診断を返す)。コアでも再 parse する | works with caveats。200 行・10 KB で parse 0.69 ms、検査・書き換え・再 parse・トークン正規形・SHA256 の一式で 3.15 ms(中央値)。禁止スニペット 8 行をすべて検出した | `Kernel.eval`、`Kernel.system`、`Object.const_get(:ObjectSpace)`、`IO.popen` を通してしまった。lint はガードレールであってセキュリティではない。`scopes:` を渡さないと、既存のローカル変数が `CallNode` と誤って解釈される |
| journal 用の正規化とハッシュ | Prism の lex トークン列、またはフィールドを絞った AST 正規形 + SHA256 | **コア** | works。空白・括弧・コメントだけが違うプログラムでは、トークンハッシュも AST ハッシュも一致した。リテラルを 3 から 4 に変えると AST ハッシュが変わった。汎用の AST 正規形は 200 行で 92 ms、絞った版は 1.75 ms | ゲストが計算したハッシュは信用しない。コアとゲストで Prism の版を揃える【推論】 |
| 作用の捕捉と、承認待ちの中断 | ルート Fiber での `Fiber.yield(Effect)`、`BasicObject` の `tools` proxy | ゲスト(経路)。**認可はコア** | works with caveats。1 effect あたり 2.78 µs(素の Fiber 往復は 0.042 µs)。拒否すると、スニペットの中に `Denied` 例外が上がった | 入れ子の Fiber(`Enumerator#next`)の中で呼ぶと、Effect が値として漏れ、journal に残らない。対策は後述 |
| 認可、秘密、ポリシー | (CRuby の機構ではなく)コアの判定、ホストのブリッジの allowlist | **コア + ホスト** | works with caveats【実測: ruby.wasm 2.10.1 / Node v26.14.0】。allowlist 化したブリッジでは、`process` の取得、`evalJs`、`.constructor` の参照、非プリミティブ引数がすべて拒否され、journal に記録された | 既定のブリッジでは、ホストの `fs` を読み、`child_process` を実行できた |
| 最小権限の書き味(API 方言) | refinements(`using` の字句スコープ)、`Data`、`Ractor.make_shareable` | ゲスト | works with caveats。スコープ内では 13 経路(`send`、`public_send`、`method`、`&:sym`、`instance_eval` 文字列など)すべてで refined 版が見えた。スコープ外ではすべて NoMethodError か NameError になった。呼び出しコストは refined 62.2 ns、plain 69.9 ns で、差はノイズの範囲だった | 付与の境界にはならない(`define_method` と `eval("using …")` で持ち出せる) |
| ホストオブジェクトの表現 | 不透明ハンドル + `BasicObject#method_missing` の proxy | ゲスト(proxy)。**表と allowlist はコア** | works with caveats。子プロセス + パイプ + JSON で 9.40 µs/呼び出し、`Ractor::Port` で 8.16 µs、ローカルの直接呼び出しで 0.08 µs。偽造ハンドルと非公開メソッドは拒否された | `repo.class` や `repo.nil?` までリモートへ飛び、`RemoteError` になった |
| 記録と再生 | effect の要求ハッシュ + 結果を JSON の journal に記録する | **コア** | works with caveats。再生結果は live と一致し、再生中の実ツール呼び出しは 0 回だった。引数の変更、順序の入れ替え、effect の追加、effect の減少の 4 種すべてで fail-stop した | effect 列は、effect を伴わない計算の変化を検出しない。状態の一致は state hash で別に確かめる |
| 決定性(時計、乱数、ハッシュ seed) | wasm では WASI の `clock_time_get` / `random_get` をホストが与える。ネイティブでは prepend や srand で上書きする | **ホスト**(wasm)。ゲスト(ネイティブ) | wasm では works【実測: Node と wasmtime-py の両方】。同じ seed の 2 インスタンスで、`Time.now`、`rand`、`shuffle`、`SecureRandom.hex`、`"abc".hash` まで完全に一致した。ネイティブでは、ピン 0〜2 で 3 回中 3 回不一致、ピン 3 で 3 回中 3 回一致した | ネイティブには `String#hash` の seed を指定する手段が見当たらなかった。決定的な時計の下では `SecureRandom` も予測可能になる |
| 予算と打ち切り | wasmtime の fuel、Node の `worker.terminate()`。ゲスト内の `Timeout.timeout`、`GC.stat` の差分 | **ホスト**(強制)。ゲスト(協調) | fuel=1e9 で clock と random を固定すると、3 回とも同じ反復(i=5279)で trap した。固定しないと 5283〜5287 とずれた。Node の terminate は 13〜14 ms で済むが、インスタンスは失われる。ネイティブの `Timeout.timeout(0.05)` は約 102 ms で発火し、Timeout なしで 16,349.9 ms かかる Bignum 変換を 245.1 ms で止めた | ゲスト内の Timeout と TracePoint の予算は、スニペット自身が無効化できる |
| 観測と計量 | `GC.stat(:total_allocated_objects)`、`Coverage.setup(eval: true)`、`:script_compiled`、`tp.enable(target:)` | ゲスト(値は参考値として扱う) | works with caveats。TracePoint は `:call` で 5.5〜5.8 倍、`:line` で 9.2〜9.6 倍、`:c_call` で 19〜19.7 倍遅くなった。**`:c_call` は一度有効にすると、無効にした後もプロセス全体が約 2.3 倍遅いまま**だった(2.14 → 4.81 ms) | `ObjectSpace.count_objects` は GC で減るので、予算の計算には使えない |
| LLM に見せる world view | `Binding#local_variables`、`ObjectSpace.memsize_of`、長さを制限した `inspect` | ゲスト(生成)。コアで切り詰める | works。8 変数で 621 文字(生の inspect は 735,038 文字、約 1:1184)。構築に 4.4 ms | binding はメソッドの中で作らないと、周囲のローカル変数が混入する。定数と `def` は表示されない |
| 失敗の報告 | Prism の構造化エラー、`Exception#detailed_message(highlight: false)`(error_highlight) | ゲスト | works【実測: Ruby 4.0.7, api_inventory】。`[:def_receiver, "expected a receiver…", line 1]` の形で返り、キャレット付きのスニペットも取れる | 4.1 の `Location#syntax_tree` は未検証 |
| 永続セッション | 1 つの `RubyVM` で専用の Binding を使い回す | ゲスト | works【実測: ruby.wasm】。ターン 1 回あたり 21〜25 µs(100 行のスニペットで 89 µs)。例外が起きてもセッションは生きていた | 起動に 159〜421 ms、メモリは起動直後から約 320 MiB |
| スナップショットと復元 | 線形メモリ + JS ハンドル表の保存と再水和 | **ホスト**(取得)。**コア**(保管) | works with caveats【実測: ruby.wasm】。下の節を参照 | メモリだけをコピーする方式では、GC の時点で壊れる |
| スキルのキャッシュ | `ISeq#to_binary(extra_data)`、`load_from_binary`、ファイルに書き出して `require` | ゲスト(コンパイル)。**コア(ソースと署名を保管)** | works【実測: Ruby 4.0.7, api_inventory】。332 バイトのバイナリが eval で 42 を返し、`extra_data` も取り出せた | バイナリ形式は版とプラットフォームの間で互換がない【ソース・ドキュメント】([ISeq docs](https://docs.ruby-lang.org/en/4.0/RubyVM/InstructionSequence.html))。`load_from_binary` は検証しない。ruby.wasm の中では未検証 |
| スキル間の衛生 | `Ruby::Box`(experimental)、`Module#set_temporary_name` | ゲスト(任意) | Box の中のモンキーパッチは main に漏れなかった【実測: Ruby 4.0.7】 | ruby.wasm の中で Box が動くかは未検証。初期設計では使わない |
| 複数エージェントの分離 | wasm インスタンスを別々に立てる。Ractor は協調的な規律にとどめる | **ホスト** | Ractor は 4.0.7 で experimental 警告が出た【実測】 | wasm での複数インスタンスは未測定 |

表から読み取れることは二つある。第一に、**強制が要る機能(認可、journal、正規化ハッシュ、打ち切り、決定性の源、スナップショットの保管)は、どれも CRuby の内部機構を必要としない。** コアの普通のコードと、ホストの import 制御で実現できる。第二に、**ゲスト側の機能の大半は、CRuby の公開 API の範囲で、ターンあたりミリ秒以下で動いた。** 「CRuby をハーネスにする」の現実的な意味は、VM の内部構造を流用することではない。ゲスト側のハーネスランタイムを、公開 API で厚く作ることである【推論】。

## Node 上の ruby.wasm を第一候補にし、打ち切りの決定性と引き換えにする

全体の構成を下に示す。

```
┌──────── 信頼コア(ネイティブ CRuby 4.0.x プロセス。秘密を持つのはここだけ) ────────┐
│ LLM ループ / 予算の決定 / ポリシー判定 / 秘密                                   │
│ Prism による正規化 + SHA256(ゲストのハッシュは信用しない)                     │
│ Journal(正本): ターンのソース, effect の要求ハッシュと結果, 時計・乱数の seed,   │
│   スナップショットのハッシュ, ruby.wasm バイナリと Prism の版                    │
│ スナップショットの保管(不透明なバイト列。コアでは展開しない)                    │
└───────────────▲──────────────────────────────┬──────────────────────┘
                │ JSON 行(effect 要求 / 結果、ターン)   │ ターンのソース + 決定的な入力
┌───────────────┴──────────────────────────────▼──────────────────────┐
│ ホスト(Node の Worker。秘密を持たない。OS サンドボックス下で動かす)【推論】       │
│ rb-js-abi-host の import を allowlist に差し替える(既定は拒否)                 │
│   capability root を 1 つだけ渡す / 引数と戻り値はプリミティブか JSON 文字列のみ  │
│ WASI: preopen なし, env は空, clock_time_get / random_get は決定的な値           │
│ ターンの間にスナップショット(線形メモリ + JS ハンドル表 + 時計と PRNG の状態)    │
│ 暴走したら worker.terminate() し、直前のスナップショットから復元する              │
├──────────────────────────── wasm の境界 ──────────────────────────────┤
│ ゲスト: ruby.wasm(CRuby 4.0。ネットワーク、スレッド、ホストの FS はない)       │
│ ハーネスランタイム(協調): 受け入れゲート / tools proxy / ルート Fiber の effect  │
│   決定性のピン / system と spawn の上書き / world view / スキル(ISeq、ファイル) │
│ LLM のスニペットは、専用メソッドで作った Binding の中で eval する                 │
└──────────────────────────────────────────────────────────────────────┘
```

コアとホストを分ける理由は、多層防御である。ブリッジの実装に穴があってゲストが Node に出られたとしても、Node は秘密を持っておらず、それ自体も OS サンドボックスの下にある【推論】。コアとホストの間の通信は、PoC 4 で測ったパイプと JSON 行の方式(9.40 µs/呼び出し【実測: ネイティブ同士】)と同じ形でよい。ただし、Node の Worker とネイティブ CRuby の間では測っていない。

境界の選び方は 3 つあり、それぞれ失うものが違う。

| 境界 | 得るもの【実測】 | 失うもの・未確認 |
|---|---|---|
| **Node 上の ruby.wasm + allowlist ブリッジ**(第一候補) | 永続セッション、ブリッジ経由のツール呼び出しと拒否の journal、時計と乱数の完全な決定化、ハンドル表込みのスナップショットと別プロセスへの復元。いずれも hardened 構成のまま動いた | **fuel がない**。打ち切りは wall-clock の `terminate()` で、非決定的なうえにインスタンスを失う【実測】。**メモリに上限を付けられない**。memory は module の中で定義されているので、1 GiB の文字列で線形メモリは 1344 MiB、ホストの RSS は 1511 MiB に達し、GC 後も縮まなかった【実測】。**既定の JS ブリッジはホストへの完全な脱出路**である【実測】。allowlist の正しさは 21 個の import への追従に依存する【推論】 |
| **wasmtime に ruby.wasm を埋め込む** | **fuel による決定的な打ち切り**。clock と random を固定すると、3 回とも同じ反復で trap した【実測: wasmtime-py 51.0.0】。clock と random の shadow も動いた | **ruby.wasm の JS ブリッジ(`rb-js-abi-host`)が使えない**ので、ツール呼び出しは WASI の fd チャネルか独自の import として自作する必要がある(**未検証**)。StoreLimits によるメモリ上限も**未検証**。command ビルドの `Module.from_file` に 5,097 ms かかった(Cranelift、キャッシュなし)【実測】。スナップショットの方式も未検証 |
| **OS サンドボックス内のネイティブ CRuby** | Ruby の完全な実装(4.0.7)、Thread と C 拡張。プロセス間の proxy は 9.40 µs【実測】 | 決定性は、ゲスト内の上書きに頼る best-effort になる。`String#hash` の seed は外から指定できず、明示的な `#hash` の呼び出しを差し替えるしかなかった【実測】。メモリのスナップショットは CRIU などに頼ることになり、未調査。境界の強さは OS サンドボックスの設定次第になる【推論】 |

Node を第一候補にする理由は、**今日、端から端まで動いた構成がこれだけだから**である。代償は、打ち切りの位置が非決定的になることと、メモリの上限がないことである。前者は「ターンの前にスナップショットを取り、kill したら復元する」ことで状態の損失に変えられる。ただし、打ち切られたターンの途中経過は再現できない。後者はホストのプロセス全体に rlimit をかけて、ホストごと落ちる形で受けるしかない【推論】。打ち切りの位置まで再現したいのであれば、wasmtime に移るしかない。その場合の最大の未知は、ツールのディスパッチ経路を自作することである。

## effect 層は実行時に経路を作り、ルート Fiber でだけ止める

PoC 2 と PoC 7、wasm の B 節から、ゲスト側の effect 層について 7 つの設計規則が得られた。どれも、素朴な実装で実際に壊れた点から導いたものである。

| 規則 | 根拠【実測】 | 設計 |
|---|---|---|
| 経路は実行時に作る。静的な書き換えは事前申告に使う | `x = tools; x.read_file("a")` は Prism による書き換えをすり抜けた。実行時の `BasicObject` proxy は、別名を経由しても effect の経路に乗った | 書き換えた結果は「このターンで出る予定の effect」としてコアに送り、journal に予告として残す。実際の唯一の経路は proxy にする |
| yield はルートのスニペット Fiber でだけ行う | `Enumerator#next` の中で呼ぶと、Effect がただの値としてスニペットに漏れ、journal は 0 件だった。Thread の中で呼ぶと `FiberError` になった。`Fiber.current` がルートのときだけ yield し、それ以外は同期でハンドラを呼ぶようにすると、4 パターンすべてで journal に残った | 同期経路の effect にも同じ seq を振る。ruby.wasm には Thread がないので【ソース・ドキュメント】([ruby.wasm README](https://github.com/ruby/ruby.wasm))、ネイティブで問題になる並行 effect の順序の非決定性は起きない【推論】 |
| `system` と `spawn` は上書きして raise させる | ruby.wasm では `system("id")` と `system("exit 3")` がどちらも `true` を返した。プロセスは起動していなかった(偽の成功) | LLM が「コマンドが成功した」と誤認しないよう、ハーネスの起動時に例外を投げる実装に差し替える。バッククォートと `IO.popen` は ArgumentError、`fork` は NotImplementedError で、こちらは正直に失敗する |
| 決定性のピンを一覧で管理する | ネイティブでは、`Time.now`、`rand` / `sample` / `Random.new`、`Process.pid`、デフォルトの `#inspect` に出るアドレス、`String#hash` をすべて固定して、はじめて state hash が 3 回中 3 回一致した。`object_id`、Hash の反復順、finalizer は分岐しなかった | wasm では、時計と乱数を import で固定すれば、`String#hash` まで一度に固定できる。`inspect` のアドレスと pid のピンは、wasm でも要るかどうか未検証なので、一覧に残して検査する。finalizer と `#hash` の値への依存は、受け入れゲートで禁止する |
| Binding は専用メソッドの中で作る | スクリプトのトップレベルで binding を作ると、ハーネス自身のローカル変数(`wv`、`raw` など)が world view に混入した。`initialize` の引数も混入した | `def self.fresh_binding = binding` のような空のメソッドで作る。ruby.wasm では `TOPLEVEL_BINDING.dup` で動いた |
| proxy は `class`、`nil?`、`inspect`、`respond_to?` をローカルで答える | `BasicObject` の proxy では `repo.class` と `repo.nil?` がリモートへ飛び、`RemoteError` になった | allowlist からローカルの応答を生成する。LLM は `obj.class` で対象を調べる癖があるからである【推論】 |
| `:c_call` の TracePoint は使わない | 一度でも有効にすると、無効にした後もベースラインが 2.14 ms から 4.81 ms に落ちたままになり、GC の後も、新しくコンパイルしたスニペットでも戻らなかった。`:line` と `:call` での残留は小さかった | 計量は `GC.stat` の差分と、`target:` で絞った `:call` に限る。`:c_call` が必要なら、使い捨てのプロセスで使う |

この表で Ruby に固有の利点が出るのは、2 行目である。PoC 2 のスニペットは、承認待ちがあっても同期の書き方のままで済んだ。`text = tools.read_file("README.md")` は、LLM から見れば普通のメソッド呼び出しである。Python の asyncio や JS の await と違い、関数の「色」が伝播しない【実測 + 推論】。ruby.wasm では、さらにこの性質を使える。effect のところでルート Fiber が止まったら、export の呼び出しをいったんホストへ返す。ホストは非同期で承認や外部 I/O を済ませ、次の export 呼び出しで Fiber を再開する。こうすると、検証していない asyncify(`evalAsync`)に頼らずに、ホスト側で非同期のツールを扱える【推論・未検証】。しかも承認を待っているあいだは export 呼び出しの外にいるので、スナップショットを取ってよい静止点になる。人の承認を何時間も待つあいだに、セッションを別プロセスへ退避できるということである。途中まで進めた Fiber ベースの Enumerator が、スナップショットからの復元後に `gen.next => 3` で続きを返したことは確認した【実測: ruby.wasm】。ただし、effect を待っている Fiber そのものを退避して復元する試験はしていない。

## スナップショットと journal は、ターンの間だけ、時計と乱数の状態ごと取る

線形メモリだけをコピーする方式は失敗した。復元した直後は、変数、クロージャ、途中まで進めた Enumerator が見えたが、GC が走ると `handle index not valid` が出て、以後 VM は `unreachable` で壊れた【実測: ruby.wasm 2.10.1】。原因は、ゲストが持つ JS 値が、ホスト側の Slab(JS ハンドル表)のインデックスとして wasm のメモリに残っていることである【推論: ソース読解】。そこで、ハンドル表も記述子(`{root}`、`{tool: name}`、`{inert}`、プリミティブ)に直列化してメモリと一緒に保存した。復元先では、`_initialize` も `ruby-init` も呼ばずにメモリを上書きし、表を新しいプロセスの capability root とツールに再水和した。この方式では、GC、20 万要素の割り当て、`GC.start` を挟んだツール呼び出しまで通った。保存前に作った `tools` が新しいプロセスのツールに繋がった(`tool-in-pid-39204`)【実測】。

| 項目 | 値【実測: ruby.wasm 2.10.1 / Node v26.14.0】 |
|---|---|
| 生のスナップショット | 335,675,392 B(320.1 MiB)。コピーに 124.5 ms |
| gzip(level 1) | 約 9.2 MiB。圧縮に 273 ms |
| 別プロセスへの復元 | インスタンス化(ゲストのコードを実行しない)38.9 ms、合計 146.6 ms / 151.3 ms(2 回) |
| ハンドル表 | 8 スロットのうち 7 つが生存 |

設計上の制約は 4 つある。第一に、**スナップショットはターンの間にしか取れない。** `ruby+stdlib.wasm` は global を 1 つも export しておらず、`__stack_pointer` や asyncify の状態を保存できないからである【実測: export は memory 1 個と関数 24 個】。第二に、**hardened 構成が前提になる。** 既定のブリッジでは、ハンドル表に `process` などの任意のホストオブジェクトが入り、直列化できない【推論】。第三に、**WASI shim 側の状態をスナップショットに含める必要がある。** 決定的な時計の tick と PRNG の状態は、メモリの外にある。今回の d_snapshot2 では含めていないので、再生と組み合わせる場合は必須の追加作業になる【推論】。第四に、この方式は ruby.wasm の内部実装(bindgen legacy の Slab のレイアウト)に依存した非公式のハックである。ruby.wasm の版を上げるたびに壊れうる【推論】。

journal とは役割を分ける。**正本は journal** であり、スナップショットは回復を速くするためのキャッシュにすぎない。journal には、各ターンについて、正規化したソースのハッシュ、effect の要求ハッシュと結果、時計と乱数の seed、ターン後のスナップショットのハッシュを記録する。ヘッダには、ruby.wasm バイナリのダイジェストと Prism の版を記録する。回復の手順は「最新のスナップショット + それ以後の journal の再生」とする。再生では、ネイティブで確かめた性質をそのまま使う。effect の結果を記録から注入するので、実ツール呼び出しは 0 回で済み、要求ハッシュが不一致なら fail-stop する【実測: Ruby 4.0.7】。kill への対処は、ターンの前のスナップショットに戻し、journal には打ち切ったことを記録して LLM に返す、という形になる。ただし、毎ターン 320 MiB をコピーする費用(コピー 124.5 ms + 圧縮 273 ms)を毎ターン払うかどうかは、LLM の待ち時間と比べて決める必要がある。差分スナップショットと wizer は試していない。

## 前回の「Ruby 固有は DSL の書き味だけ」を改める

前回の報告は、言語機構を取り除いた後に残るのは言語に依存しない統治の問題だとした。そして Ruby 固有の貢献は「`method_missing` やブロックによる語彙だけ」で、それも未計測だとした。その結果、Cognitive Effect System を「捨てる」、Prism を「制御平面での静的解析に限る」、Fiber を「シリアライズできず、スナップショットを複雑にする」と判定していた。今回の証拠は、この判定のうち三つを覆す。一方で、残すべき部分もある。

覆す一つ目は、Fiber である。前回は「サンドボックス内の Fiber ハンドラは改ざんでき、寄与を測れない」として捨てた。しかし、認可がコアにある以上、ゲストのハンドラが改ざんされても安全は損なわれない。失うのは journal の網羅性だけで、それもホスト側のブリッジの journal と突き合わせれば検出できる【推論】。Fiber の寄与は測れた。effect 1 回の中断は 2.78 µs、live → replay の結果は一致、分岐 4 種はすべて fail-stop した【実測】。「シリアライズできない」という反論も、同じバイナリ内での線形メモリのスナップショットに限れば当たらない。途中まで進めた Fiber が別プロセスで続きを返したからである【実測】。二つ目は、Prism である。前回は「コア側に限る」としたが、ゲスト側でも使う価値がある。`scopes:` で既存の binding のローカル変数を渡した parse、構造化された構文エラー、`detailed_message` は、LLM への修復フィードバックの質を直接左右する。しかも 200 行で約 3 ms で済む【実測】。三つ目は、refinements である。前回は「動的な切り替えには使えない」として退けた。しかし、字句スコープであること自体が利点になる。スキルファイルごとに `using Harness::Dialect::ReadOnly` を宣言させれば、そのファイルの中だけ API の意味を変えられ、`send` や `&:sym` まで一貫して効く。費用もかからなかった【実測】。

ただし、新しい証拠の多くは Ruby に固有のものではない。正直に分けると、下の表のようになる。

| 項目 | Ruby / ruby.wasm の状況 | Python・JS との比較 |
|---|---|---|
| 色のない中断(Fiber) | 同期の書き方のまま effect で止められる【実測】 | **Ruby が上**。Python の generator と asyncio、JS の async/await は色付きである【推論】 |
| 字句スコープの API 方言 | refinements【実測】 | **Ruby に固有**。JS の SES Compartment によるグローバルの差し替えが近い【推論】 |
| parse と AST | Prism を標準で使え、`scopes:` と言語組み込みのパターンマッチがある。4.1 では `Method#syntax_tree`(experimental)が加わる【ソース・ドキュメント】([Feature #21795](https://bugs.ruby-lang.org/issues/21795)) | **ほぼ同等**。Python の `ast` は安定していて、`ast.unparse` もある【推論】 |
| 作用の監査フック | 専用のものがない。`:c_call` の TracePoint で代用すると、プロセスが恒久的に約 2.3 倍遅くなる【実測】 | **Python が上**。PEP 578 は、`open`、`exec`、`compile`、`socket` などのイベントに名前を付けてフックできる。ただし sandbox ではないと PEP 自身が明言している【ソース・ドキュメント】([PEP 578](https://peps.python.org/pep-0578/)) |
| プロセス内の capability 規律 | Box は定義を分けるだけで、オブジェクトグラフも ambient authority も分離しない【実測】 | **JS が上**。SES の `lockdown()` と `harden()` は intrinsics を改ざんできなくし、Compartment は「既定で ambient authority を持たない」【ソース・ドキュメント】([SES README](https://github.com/endojs/endo/blob/master/packages/ses/README.md))。Python の subinterpreter は、オブジェクトをコピーして厳密に分ける【ソース・ドキュメント】([PEP 734](https://peps.python.org/pep-0734/)) |
| ハッシュ seed の固定 | ネイティブでは指定する手段が見当たらない。wasm では `random_get` 経由で固定できた【実測】 | **Python が上**(ネイティブ)。`PYTHONHASHSEED` がある【ソース・ドキュメント、本調査で再取得せず】([Python docs](https://docs.python.org/3/using/cmdline.html#envvar-PYTHONHASHSEED)) |
| スキルのバイナリキャッシュ | ISeq の `to_binary`。`extra_data` に承認 ID を埋め込める【実測】 | **ほぼ同等**。Python には `.pyc` がある【推論】 |
| world view | 1:1184 に圧縮できた【実測】 | **言語の差はほぼない**。`repr` を切り詰めれば同じことができる。Ruby の上乗せは、allocation trace と疑似ファイル名によって「どのターンが作ったか」を帰属できる点である【推論】 |
| 永続セッション、スナップショット、決定化 | ruby.wasm で動いた【実測】 | **wasm と WASI の性質であって、Ruby の性質ではない**。Python を wasm に載せた場合に同じことができるかは、本調査では検証していない【推論】 |

改めた判定は次のとおりである。**Ruby 固有の貢献は、DSL の書き味に加えて、(1) 色のない中断による effect 層の単純さ、(2) 字句スコープの API 方言、(3) 協調的なガードレールの道具一式が標準で揃っていること、の三つである。** 一方、永続化と決定化は wasm の手柄で、作用の監査と in-process の capability 規律では Python と JS が上である。前回が初期設計から外した Cognitive Effect System は、「協調層として残す」に変える。安全のための強制は、これまでどおりコアに置く。また前回の H3(DSL の効き目)は、LLM の成功率への効果がまだ測られていない仮説のまま残る。今回の PoC は LLM を一度も呼んでいない。

## 未検証のまま残っている項目を、リスクの大きい順に並べる

| 順位 | 項目 | なぜ危険か | 失敗したときの退路 |
|---|---|---|---|
| 1 | ゲスト側の effect 層(Fiber、proxy、ピン)を ruby.wasm の中で動かすこと | PoC 2 と PoC 7 はネイティブでしか動かしていない。wasm 版の Fiber 実装の上で、ルート Fiber の判定と yield が同じように振る舞うかは分からない | effect を Fiber ではなく同期のブリッジ呼び出しにする(非同期ツールを諦める) |
| 2 | 時計と PRNG の状態を含めたスナップショットから復元した後、再生が一致すること | d_snapshot2 は WASI shim の状態を含めていない。復元後に時刻列や乱数列がずれると、再生の一致が崩れる | 復元のたびに seed を journal から再設定し、state hash で検出する |
| 3 | allowlist ブリッジの網羅性と、ruby.wasm の版への追従 | 21 個の import を 1 つ見落とすと、ホストへの完全な脱出路が開く(既定の状態で実測済み)。スナップショットは非公式な Slab のレイアウトに依存している | ruby.wasm の版を固定する。未知の import は throw する。ホストを OS サンドボックスに置き、秘密を持たせない |
| 4 | Node でのメモリ上限 | 1 GiB の文字列でホストの RSS が 1511 MiB になり、縮まなかった【実測】 | ホストのプロセスに rlimit をかけ、超えたら kill して復元する |
| 5 | wasmtime でのツールのディスパッチ(WASI チャネル)と StoreLimits | 決定的な打ち切りを得るための唯一の道だが、経路が一本も動いていない | Node のまま、wall-clock での打ち切りを受け入れる |
| 6 | effect を待っている Fiber を、スナップショットを挟んで再開すること | 「承認待ちのあいだに退避する」設計の根幹である | 承認待ちのあいだはインスタンスを生かしたままにする |
| 7 | 毎ターンのスナップショットの費用と、差分スナップショットや wizer | 320 MiB のコピーがターン数に比例して積み上がる | 数ターンごとに間引き、journal の再生で埋める |
| 8 | ruby.wasm の中での Prism の受け入れ検査の速度、およびコア(4.0.7)とゲスト(4.0.0)で parse の意味が一致すること | 受け入れ検査はネイティブでしか測っていない。コアとゲストの版がずれると、正規化ハッシュの意味がずれる | 正規化はコアだけで行い、ゲストは診断に限る |
| 9 | 非同期のホストツール(`evalAsync` / `JS::Object#await`) | 「effect で export を抜ける」方式が使えない場合の代替だが、試していない | 同期ツールに限る |
| 10 | 受け入れゲートで `using` を禁止すれば、refinement の自己付与を防げるか。`Fiber::Scheduler` のフックがどこまで発火するか(自作のスケジューラが `SystemStackError` で落ちた) | どちらも協調層の品質の問題で、安全には関わらない | 協調層の欠陥として受け入れる |
| 別枠 | Ruby が Python に対して、LLM の成功率やトークン数で非劣性を示せるか(前回の H3) | 工学上のリスクではなく、構想の価値そのものに関わるリスクである | 言語に依存しないコアと journal は、ほかの言語にも載せ替えられる |

## 次の一歩は、1 ターンを端から端まで通す最小の試作である

最初に作るのは、次の 1 本の経路だけである。LLM が 1 ターン分のスニペットを返す。コアがそれを Prism で受け入れ、正規化してハッシュを取る。ruby.wasm のゲストが、専用の Binding の中で eval する。ツールの呼び出しは、allowlist ブリッジを通ってコアで認可される。コアが journal に記録する。ターンの間にスナップショットを取り、別プロセスで復元する。最後に、journal から再生する。構成は、コアがネイティブの CRuby 4.0.x、ホストが Node の Worker と hardened ブリッジ、ゲストが `@ruby/4.0-wasm-wasi` 2.10.1 で、すべての版を固定する。ゲスト側のランタイムに入れるのは、ルート Fiber の effect、`tools` の proxy(`class` などはローカルで答える)、`system` と `spawn` の上書き、専用メソッドでの Binding 作成、world view だけにする。Box、Ractor、TracePoint、ISeq のキャッシュは後回しにする。コードの変更はリポジトリで実装担当に引き渡すので、本報告は仕様の入力までとする。

終了条件は、下の 7 つの指標で判定する。**閾値は利用者が数値で決める**。本報告では値を提案しない。

| # | 指標 | 測り方 | 閾値(要決定) |
|---|---|---|---|
| E1 | 再生の一致 | 台本化したターン列について、live の state hash と、journal から再生した state hash が一致する割合 | 一致率 ≥ ［ ］ |
| E2 | 乖離の検出 | 引数の変更、順序の入れ替え、effect の追加と減少、時計と乱数のずれを注入したとき、fail-stop した割合と、検出後に出た新しい作用の件数 | 検出率 ≥ ［ ］、検出後の作用 = ［ ］件 |
| E3 | スナップショットと復元 | 別プロセスへ復元した後、さらに K ターン進めた state hash が、復元しなかった実行と一致するか。あわせて、復元時間の p95 とスナップショットのサイズ | K = ［ ］、p95 ≤ ［ ］ms、サイズ ≤ ［ ］MiB |
| E4 | 脱出試験 | poc_wasm の E 節の経路(`process`、`evalJs`、`.constructor`、非プリミティブ引数、Error オブジェクト)と、ruby.wasm の版を上げたときに増えた import について、拒否された割合。ブリッジの journal とコアの journal の件数が一致するか | 拒否率 = ［ ］、件数の不一致 = ［ ］ |
| E5 | 暴走の回収 | 無限ループのターンを、予算を超えてから何 ms で kill できたか。直前のスナップショットに戻した後の state hash が一致するか | 回収 ≤ ［ ］ms、一致 = ［ ］ |
| E6 | 1 ターンのハーネスの費用 | 受け入れ検査 + eval + journal + スナップショットにかかる時間を、LLM の待ち時間と比べる | ≤ ［ ］ms、または LLM 待ちの ≤ ［ ］% |
| E7 | LLM ループでの実用性 | 実際の課題 1 つを、決めたターン数以内で完了できるか。world view のトークン数 | ターン数 ≤ ［ ］、world view ≤ ［ ］トークン |

分岐の規則も先に決めておく。E3 を満たせなければ、スナップショットを使わず、journal の再生だけで回復する構成に縮退する。E4 を満たせなければ、Node のブリッジを諦め、wasmtime と WASI チャネルを試す段階に進む(未検証項目の 5)。E1 と E2 がネイティブでは通ったのに wasm で崩れた場合は、未検証項目の 1 と 2 のどちらが原因かを切り分ける。境界を Node と wasmtime のどちらにするかは、打ち切りの決定性をどこまで要求するかで決まる。これは利用者に決めてもらう必要があり、決定は記録として残す。

## 上流への貢献候補(すべて仮説)

PoC が突き当たった壁から、上流に出す価値のありそうな候補を抽出した。どれも、必要性を示したのは今回の PoC だけで、上流の議論はまだ調べていない。

| 候補 | 対象 | 根拠 |
|---|---|---|
| ハッシュ seed を指定できるようにする(環境変数か API) | CRuby | ネイティブでは、`String#hash` の seed を外から固定する手段が見当たらず、ピン 3 は明示的な `#hash` の呼び出しを差し替えるしかなかった【実測】。wasm では `random_get` 経由で固定できたので、実装上の障害は小さいと考えられる【推論】 |
| PEP 578 型の、名前の付いた作用イベントのフック(`open`、`spawn`、`eval`、`require`、`socket` など) | CRuby | 現状の代用品である `:c_call` の TracePoint は、プロセスを恒久的に約 2.3 倍遅くした【実測】。セキュリティではなく協調的な観測のための提案として出す。残留する遅さの原因も、ソースで確認したうえで報告する価値がある【推論】 |
| スナップショットと復元の公式な支援。JS ハンドル表の export と、静止点の定義 | ruby.wasm | メモリだけのコピーは GC で壊れ、非公式な Slab のフックでしか動かなかった【実測】 |
| deny-by-default の import モードと、capability root の注入 API。`instantiateModule` で `RubyVM` のサブクラスや `getImports` を差し込めるようにする | ruby.wasm | 既定ではホストへの完全な脱出路がある【実測】。PoC では、インスタンス化の 10 行ほどを書き直す必要があった【実測】 |
| `system` / `spawn` のスタブを、成功ではなく `NotImplementedError` にする | ruby.wasm | プロセスを起動していないのに `true` を返した【実測】 |
| JS を介さないホスト関数の経路(WASI の独自 import の文書化) | ruby.wasm | wasmtime に埋め込むと、ツールのディスパッチ経路がなくなる【実測 + 推論】 |
| 4.0 の npm パッケージの不備を直す | ruby.wasm | `@ruby/4.0-wasm-wasi@2.10.1` の tarball に `dist/esm` と `dist/cjs` がなく、`package.json` の exports が存在しないファイルを指している【実測】 |

前回の報告は、上流化候補を ivar 代入のトレース(#15854)くらいだと書いた。今回、具体的な候補が増えたのは、ハーネスの機能から出発して実際に動かしたからである。とくに ruby.wasm 側の 5 件は、どれも第一候補の構成が依存している部分にあたる。

## Conclusion

問いの立て方を変えると、答えの形も変わった。VM の内部構造からハーネスの機能を連想する方向では、Shapes も write barrier も比喩に終わった。ハーネスの機能から CRuby の公開 API へ向かう方向では、ほぼすべての機能に実用的な速度の実装が見つかった。そのうえで、強制だけは同じ VM に置けないという一つの制約で、配置が決まった。「CRuby そのものをハーネスにする」の正しい意味は、**CRuby を二度使うこと**である。一度目は、秘密を持つ小さなネイティブの信頼コアとして使う。二度目は、wasm の境界の内側で、協調的なハーネスランタイムを厚く持つゲストとして使う。この二つをつなぐのは、allowlist 化したブリッジと journal だけである。

この配置で、Ruby の価値の測り方も変わる。前回は、Ruby の価値は「DSL が LLM に効くか」という未計測の一点に賭けられていた。今回は、色のない中断と字句スコープの方言という、エージェントのコードを単純にする具体的な機構が加わった。一方で、永続化と決定化の手柄は wasm に返し、監査と capability 規律では Python と JS に一歩譲った。次に答えるべき問いは「CRuby でできるか」ではない。**「Node の上で 1 ターンを端から端まで、再生の一致と復元の一致を保ったまま回せるか」** である。そして、その合否の線を数値で引くのは利用者である。
