# 参考文献は実在した、設計の芯は比喩だった

結論から書く。ChatGPT が書いた RAX 設計書の参考文献、Ruby プロジェクト、CRuby のソースパスは、**一次資料で確認した範囲ではすべて実在した**。エージェント・LLM プログラミング・圧縮書式の文献20件、Ruby 関連14件、CRuby のソースパス18件のうち、捏造されたものは1件もない。前段のレビューでは、Ruby の項目や論文のいくつかを「幻覚かもしれない」と推測したが、その推測は外れたので、ここで訂正する。問題は捏造ではなく、**取り違えと誇張**にある。AgentSpec には同名の別論文が3本あり、JIT-Agent は JIT コンパイルではなくハーネス生成の研究である。gem の `omakase` は2013年の空のプレースホルダで、実体は `omakase-agents` だ。Harnas は Ruby gem ではなく言語中立の仕様で、MagLev は開発が終了している。§4 の CRuby 機構表を ruby/ruby master（2026-12-16）のソースと NEWS で読み直すと、23行のうち VM の内部に触れずに使えるのは13行で、どれも**普通の Ruby ライブラリが使う公開機能**だった。Object Shapes、write barrier、ZJIT HIR の「effect」、guard/deopt は、エージェントの意味論とは無関係な内部最適化である。さらに、Ruby 4.0.7 を `RUBY_BOX=1` で実際に動かしたところ、**Ruby::Box の中のコードが `Ruby::Box.main.eval` でホスト側のポリシー判定を false から true に書き換え、`ObjectSpace` でホストの秘密を読み出した**【実測】。同じ VM の中に信頼境界はない。主要なテーマには、どれも直接の先行例がある。NVIDIA の NOOA は、オブジェクトをエージェントにする設計に加えて、版番号つきのスナップショットによる再開をすでに実装している。Ruby の Omakase、Enclave、Gemlings は、持続する Ruby のコード実行を提供している（境界は弱い）。そのため、RAX に残る新規性は**2点と、条件付きの1点**まで狭まる。1点目は、LLM が毎ターン書くコードを journal 上の値として扱う耐久実行のうち、**乖離の検出、要求ハッシュ付きの冪等性、版をまたぐ再生、敵対的な非決定性**という、既存の耐久実行系にインタプリタを載せたときに壊れる部分である。2点目は、検証済みのスキルにガードと依存ハッシュによる無効化を付けて昇格させる仕組みである。条件付きの1点は、**CRuby の完全な意味論を強い境界（wasm か OS）の中で持続させ、復元の一致率を測ること**である。Golem など、耐久実行やスナップショットの先行例の一部は本調査で確認できておらず、新規性の主張はそれらとの比較を残している。どれも言語に依存しないので、Ruby を使う理由は計測で示す必要がある。改訂設計の第一候補は、決定性の要件から、gVisor 上の CRuby ではなく **ruby.wasm の長寿命インスタンス**に改めた。根拠の格は【査読】（査読付きの会議・論文誌）、【プレプリント】（arXiv のみ）、【自己申告】（提供元の README、公式文書、自社の数値）、【実測】（今回 Ruby 4.0.7 で実行して得た結果）で区別する。【実測】と書いていない CRuby の挙動は、ソースと NEWS を読んで得た推論である。

## 全34件が実在し、注意が要るのは名前や役割の取り違え

検証の方法は、arXiv API で要旨を直接読む、GitHub API と rubygems API でメタデータを取る、公式文書を読む、の3つである。前段のレビューでは Harnas、SecurityBox、Kobako、HASP、SkillCompiler などを幻覚候補に挙げたが、すべて実在した。ただし実在の仕方には大きな幅がある。2026年のプレプリントは査読されておらず、Ruby プロジェクトの多くは単独の保守者が作っていてスターも少ない。TOON、ISON、GCF の数値は、ほぼ自己申告しかない。注意が要るのは、表で「題名が異なる」「同名の別物」「EXISTS BUT DIFFERENT」「discontinued」と判定した項目である。CodeAct、LMQL、AgentSpec、Compositional Generalization、AHE、JIT-Agent、RubyLLM のコード実行、RubyLLM Code Mode、Omakase、Harnas、MagLev がこれに当たる。数え方（AHE の2本を1件とするかなど）で件数が変わるので、見出しから数は外した。

### エージェント・LLM プログラミング・書式（20件）

| 設計書での呼称 | 判定 | 実際の題名 / ID | 格 | 実際の主張と設計上の注意 |
|---|---|---|---|---|
| Recursive Language Models | EXISTS | Zhang, Kraska, Khattab, arXiv 2512.24601 | プレプリント | 長いプロンプトを外部環境として扱い、コードで再帰的に自分を呼ぶ。GPT-5 で、コンパクション（文脈の要約）方式に対して +26%、サブ呼び出し付き CodeAct に対して +130%（中央値）([arXiv](https://arxiv.org/abs/2512.24601)) |
| DSPy | EXISTS | 2310.03714。ICLR 2024 の採録版は題名が "…into State-of-the-Art Pipelines" | 査読 | 宣言的モジュールのプロンプトとデモを、指標に照らしてコンパイラが最適化する。GPT-3.5 で few-shot 比 +25%([arXiv](https://arxiv.org/abs/2310.03714), [ICLR 2024](https://proceedings.iclr.cc/paper_files/paper/2024/hash/f1cf02ce09757f57c3b93c0db83181e0-Abstract-Conference.html)) |
| CodeAct | EXISTS（題名が異なる） | "Executable Code Actions Elicit Better LLM Agents", ICML 2024, 2402.01030 | 査読 | Python コードを行動空間にすると、JSON・テキストより成功率が最大20%高い([arXiv](https://arxiv.org/abs/2402.01030))。同名の無関係な 2408.02193 と混同しないこと |
| LMQL | EXISTS（題名が異なる） | "Prompting Is Programming", PLDI 2023, 2212.06094 | 査読 | 制約付きデコーディングで26〜85%のコスト削減([arXiv](https://arxiv.org/abs/2212.06094)) |
| SGLang | EXISTS | 2312.07104, NeurIPS 2024 | 査読 | 推論サーバ側の構造化実行（RadixAttention）。スループット最大6.4倍([arXiv](https://arxiv.org/abs/2312.07104))。ハーネスではなく推論系の研究 |
| Voyager | EXISTS | 2305.16291。TMLR 2024（研究室ページによる。OpenReview は未確認） | 査読（二次資料で確認） | 実行可能コードのスキルライブラリ。ユニークアイテム3.3倍([arXiv](https://arxiv.org/abs/2305.16291), [UT Austin](https://rpl.cs.utexas.edu/publications/2024/03/14/wang-tmlr24-voyager/)) |
| DreamCoder | EXISTS | 2006.08381, PLDI 2021 | 査読 | wake-sleep によるライブラリ学習([arXiv](https://arxiv.org/abs/2006.08381)) |
| LILO | EXISTS | 2310.19791, ICLR 2024 | 査読 | LLM による合成 + Stitch による圧縮 + AutoDoc による命名。3つのベンチで DreamCoder を上回る([arXiv](https://arxiv.org/abs/2310.19791)) |
| Meta-Harness | EXISTS | 2603.28052 | プレプリント | ハーネスのコードを、過去候補のソース・スコア・トレースを読みながら外側ループで探索する。分類タスクで +7.7pt、コンテキストは4分の1([arXiv](https://arxiv.org/abs/2603.28052)) |
| AgentSpec | EXISTS（同名3本） | ポリシーの文脈なら "Customizable Runtime Enforcement for Safe and Reliable LLM Agents", ICSE 2026, **2503.18666** | 査読 | trigger・predicate・enforcement からなる規則 DSL を実行時に検査する。コードエージェントで90%超の危険実行を阻止し、オーバーヘッドはミリ秒級([arXiv](https://arxiv.org/abs/2503.18666))。2606.14674（エンボディド向けの足場仕様）と 2608.24004（投機的デコーディング）は別物 |
| HASP | EXISTS | "Harnessing LLM Agents with Skill Programs", 2605.17734 | プレプリント | スキルを実行可能な Program Function にし、失敗しやすい状態で発火するガードとして使う。多段 ReAct 比 +25%([arXiv](https://arxiv.org/abs/2605.17734)) |
| SkillCompiler | EXISTS | "Compile Away Uncertainty", 2610.39508 | プレプリント | テキストのスキルを操作に分解し、明確に定まる部分だけを検証済みプログラムにコンパイルして、残りは LLM に任せる（ハイブリッド骨格）。最大 +32.33%([arXiv](https://arxiv.org/abs/2610.39508)) |
| JIT-Agent | EXISTS BUT DIFFERENT（JIT の根拠としては） | 2608.25593 | プレプリント | タスクごとのハーネスを生成・修復・進化させるモデルを訓練する研究で、コードの JIT コンパイルとは無関係([arXiv](https://arxiv.org/abs/2608.25593)) |
| NVIDIA Object-Oriented Agents | EXISTS | NOOA, Furgale et al., 2607.20709 | プレプリント（実装は自己申告） | エージェントを Python オブジェクトにする。メソッドが行動、フィールドが状態、docstring がプロンプト、型注釈が契約で、本体が `...` のメソッドは LLM が補完する。要旨に数値はない。リポジトリには版つきスナップショットによる再開がある（後述）([arXiv](https://arxiv.org/abs/2607.20709), [GitHub](https://github.com/NVIDIA-NeMo/labs-OO-Agents)) |
| Agentic Harness Engineering | EXISTS（2本） | AHE 2604.25850、AHE Beta 2611.24924 | プレプリント | ファイル単位で差し戻せるハーネス編集。各編集に予測を付け、次の回で検証する（要旨の言う「反証可能な契約」）。Terminal-Bench 2 の pass@1 が 69.7% → 77.0%([arXiv](https://arxiv.org/abs/2604.25850), [Beta](https://arxiv.org/abs/2611.24924)) |
| State-Transfer Auditing | EXISTS | 2611.23346（著者2名） | プレプリント | 状態の移転をすべてハッシュ連鎖の記録で監査し、同じ記録から因果帰属、最小権限、再生耐性つき認可、IFC、トランザクション回復を得る([arXiv](https://arxiv.org/abs/2611.23346)) |
| Compositional Generalization in LLM Harnesses | EXISTS（題名を言い換え） | "Language Model Harnesses can be Compositional Generalizers", 2611.28298 | プレプリント | RL で訓練した RLM 型ハーネスが、2〜64倍長いタスクに汎化する([arXiv](https://arxiv.org/abs/2611.28298)) |
| TOON | EXISTS | toon-format/toon | プロジェクト自己申告 | 独立評価は総じて不利。エージェントループでは最大18%のトークン削減と引き換えに精度が約9pt下がり、マルチターンでパース失敗が連鎖する。短い文脈では節約が相殺され、ネイティブ対応のないモデルでは構造の正確さが落ちる([arXiv 2605.29676](https://arxiv.org/abs/2605.29676), [2603.03306](https://arxiv.org/abs/2603.03306), [2601.12014](https://arxiv.org/abs/2601.12014)) |
| ISON | EXISTS（小規模） | PyPI `ison-py` 1.2.0 | プロジェクト自己申告 | JSON 比30〜70%減という主張の根拠は、例示1件（87 対 34 トークン）だけ([PyPI](https://pypi.org/project/ison-py)) |
| GCF | EXISTS（小規模） | blackwell-systems/gcf | プロジェクト自己申告 | 「50〜92%減」「全フロンティアモデルで理解率100%」と主張するが、版ごとに数値が変わり、独立評価はない([GitHub](https://github.com/blackwell-systems/gcf)) |

### Ruby プロジェクト（14件と関連1件）

| 設計書での呼称 | 判定 | 実体 | 格 | 実際に何をするか |
|---|---|---|---|---|
| RubyLLM | EXISTS | `ruby_llm` v2.2.3（2026-11-18） | 自己申告 | 複数プロバイダに対応したチャット、ツール、エージェント、コード実行、スキルの枠組み。「resume across jobs」をうたうが、仕組みは未確認([GitHub](https://github.com/crmne/ruby_llm)) |
| RubyLLM のコード実行 | EXISTS BUT DIFFERENT | `with_code_execution` | 自己申告 | Ruby（既定）、Python、JS、shell を `mxc` の OS サンドボックス（Bubblewrap、Seatbelt、ProcessContainer）で実行する。呼び出しごとに新しい空のディレクトリで動き、ファイル以外は持ち越さない([rubyllm.com](https://rubyllm.com/code-execution/))。**「Python しか実行しない」という見方は誤り**で、本当の code mode（コードの中からツールを呼ぶ）でもない |
| RubyLLM Code Mode | EXISTS（第三者製） | `juneira/ruby_llm-code_mode` 0.6.0、5スター | 自己申告 | Ruby だけを ruby.wasm（SecurityBox）で実行し、`SB.call` でホストのツールや MCP を呼ぶ。「実行をまたいで状態を持ち越さない」([GitHub](https://github.com/juneira/ruby_llm-code_mode))。RubyLLM の公式機能として引用すると誇張になる |
| DSPy.rb | EXISTS | `dspy` 1.0.2 | 自己申告 | Sorbet で型付けした DSPy の移植。CodeAct は `dspy-code_act` にあり、README 自身が「サンドボックスも権限境界も提供しない」と書く([GitHub](https://github.com/vicentereig/dspy.rb)) |
| RLM.rb | EXISTS | `rlm-rb` 0.2.0、0スター | 自己申告 | RLM の実行基盤。サンドボックスは Subprocess、Docker、Remote、Wasm から差し替えられる([GitHub](https://github.com/dpaluy/rlm-rb)) |
| Omakase | EXISTS BUT DIFFERENT（名前） | `omakase-agents` 0.4.0（esshka/omakase）。gem `omakase` は2013年の "Coming soon" | 自己申告 | エージェントはオブジェクトで、本体のないメソッドはモデルが書く。生成コードはプロセス内で `instance_eval` され、サンドボックスではないと明記している。永続化の既定は DB の行からの再構築で、`Marshal.dump` は途中再開用の「escape hatch」にすぎない。生成の途中では再開しない。スキルは SKILL.md 形式([GitHub](https://github.com/esshka/omakase)) |
| Gemlings | EXISTS | `gemlings` 0.4.0 | 自己申告 | smolagents 風の CodeAgent。変数はステップをまたいで持続する。`:box` 実行器は `BoxExecutor < ForkExecutor` で、fork した子プロセスの中で Ruby::Box を作り、定義の漏れを防ぐ。安全境界は持たず、Docker 実行器は ROADMAP 上の未実装項目([sandbox.rb](https://github.com/khasinski/gemlings/blob/main/lib/gemlings/sandbox.rb), [ROADMAP](https://github.com/khasinski/gemlings/blob/main/ROADMAP.md)) |
| Harnas | EXISTS BUT DIFFERENT | 言語中立の仕様（Tedo-ai/harnas、v0.22.0 開発中）と Ruby 参照実装。gem は存在しない | 自己申告 | 型付きイベントの追記専用ログ、プロバイダ形式への射影、適合性テスト([GitHub](https://github.com/Tedo-ai/harnas)) |
| SecurityBox | EXISTS | `security_box` 0.7.0 | 自己申告 | CRuby 4.0 を ruby.wasm（wasip1）と wasmtime で実行する。燃料、時間、メモリを制限し、ホストへの RPC は同期で1回の eval あたり最大1000回。「eval ごとに wasm プロセス1つなので残留状態はゼロ」([GitHub](https://github.com/juneira/security_box)) |
| Temporal Ruby SDK | EXISTS | `temporalio` 1.13.0、2025-10-01 に GA | 自己申告 | 決定的な独自 `Fiber::Scheduler` で Fiber の実行順序を固定し、`TracePoint` で `sleep`・`Time.now`・`Thread.new` などの不正呼び出しを検出する。決定性の本体は、イベント履歴の再生と SDK が与える決定的な API にある([GitHub](https://github.com/temporalio/sdk-ruby)) |
| MagLev | discontinued | GemStone/S 上の Ruby。最終版は 1.2.0 Alpha 4（2013年）、リポジトリはアーカイブ済み | 自己申告 | 永続ルートから到達可能なオブジェクトを ACID トランザクションで透過的に永続化する([Wikipedia](https://en.wikipedia.org/wiki/MagLev_(software)), [GitHub](https://github.com/MagLev/maglev))。終了理由を述べた一次資料はない |
| mruby | EXISTS | 4.1.1（2026-12-09） | 自己申告 | 組み込み用の軽量 Ruby([GitHub](https://github.com/mruby/mruby/releases)) |
| Kobako | EXISTS | `kobako` 0.35.0 | 自己申告 | mruby を Wasm で実行し、ホストの機能を「Service」として注入する。実行間で何も持ち越さないが、`preload` でゲストのコードを毎回の実行に再生できる。0.9.1 未満には**サンドボックスを完全に脱出できる CVE-2026-55107** があった([GitHub](https://github.com/elct9620/kobako), [OSV](https://osv.dev/vulnerability/CVE-2026-55107)) |
| ruby.wasm | EXISTS | ruby/ruby.wasm、gem 2.10.1 | 自己申告 | CRuby の wasm32-wasip1 移植とブラウザ版。標準で文書化されたホスト接点は WASI p1 と JS 連携だけで、独自 import には独自イメージのビルドが要る([GitHub](https://github.com/ruby/ruby.wasm)) |
| Enclave（設計書になし、関連） | EXISTS | rubymonolith/enclave 0.2.0、53スター | 自己申告 | mruby をプロセス内に埋め込み、AI エージェント向けの「stateful REPL」を提供する。「State persists between evals」。`timeout:` と `memory_limit:` は任意で、既定は無制限([GitHub](https://github.com/rubymonolith/enclave)) |

この表から言えるのは、Ruby で code-as-action を行う部品はすでに揃っているが、**どれも成熟していない**ということだ。2026年の LLM エージェント系 gem に限れば、RubyLLM と DSPy.rb を除くと、スターが一桁から数十の個人プロジェクトである。サンドボックスの多くは、プロセス内 eval、fork、サブプロセス、あるいは自ら「サンドボックスではない」と明記したものにとどまる。持続するサンドボックスについては、Enclave（mruby、プロセス内、持続あり）と Gemlings（fork + Box、持続あり、安全境界なし）がすでにある。欠けているのは、**CRuby の完全な意味論を、wasm か OS の強い境界の中で長寿命に動かす組み合わせ**である。「Ruby をエージェントの行動言語にした研究論文」は、前段の調査では見つからず、今回もそれを覆す論文は出てこなかった。ただし、これは不在についての探索結果であって、確定した事実ではない。

## §4 の23行のうち、VM の内部に触れずに使えるのは13行で、どれも普通の公開 API

CRuby の確認は master のコミット a616f00（API 4.1、最新安定版は 4.0.10、4.1.0-preview2 は 2026-12-08）に対して行った。4.1 の記述は未リリースの開発版（master の NEWS、preview2 時点）にもとづく。設計書が挙げた vm_core.h、shape.c、zjit/ など18のパスはすべて存在する([ruby/ruby](https://github.com/ruby/ruby))。しかし、ファイルが存在することは、それが API であることを意味しない。公開されているのは `include/ruby/*.h` と文書化された Ruby クラスだけである。以下では各行を3つに分類した。(A) 純 Ruby の公開 API で実現できる。(B) C 拡張、VM パッチ、または experimental・不安定な API が要る。(C) 比喩にとどまる、あるいは実現できない。分類は筆者の判断である。【実測】の行は、Ruby 4.0.7（rv で管理、`RUBY_BOX=1`）で実行して確かめた。

| §4 の機構 → 設計上の用途 | 分類 | 理由 |
|---|---|---|
| Prism → プログラム解析 | A | 3.4 から既定のパーサで、gem として公開されている。4.1 開発版では `Method#syntax_tree` が加わった。組み込みの `Ruby::Prism` は「マイナー版間で変わりうる」ので gem 版を使う([NEWS](https://github.com/ruby/ruby/blob/master/NEWS.md)) |
| YARV → エージェントプログラムの実行 | A | Ruby を実行するというだけの話で、特別な仕組みは要らない |
| ISeq → 能力の解析 | B | 公開されているが、文書に「どの版でも変わりうる」と明記されている([iseq.c](https://github.com/ruby/ruby/blob/master/iseq.c))。Prism の AST で代替すべき |
| Control Frame → 実行位置の観測 | B | 内部構造（vm_core.h）。純 Ruby で取れるのは `caller_locations` と TracePoint の粒度まで。`debug.h` の API は「experimental」([debug.h](https://github.com/ruby/ruby/blob/master/include/ruby/debug.h))。ZJIT の軽量フレームでは、フレーム自体が実体化されないことがある |
| Execution Context → エージェントの状態 | C | 内部構造で、シリアライズできない。Marshal は Proc と Fiber で `no _dump_data is defined` を出して失敗した【実測】。Binding も同じ経路で失敗するはずだが、こちらはソースからの推論で未実行([marshal.c](https://github.com/ruby/ruby/blob/master/marshal.c))。状態は明示的なデータとして持つべき |
| Object Heap → エージェントの世界 | A（ただし §9 と衝突） | オブジェクトとしては作れる。しかし世界状態をエージェントのコードと同じヒープに置くと、信頼境界の内側に置けない（次節） |
| Object Shapes → 知識構造の観測 | C | `RubyVM::Shape` は `SHAPE_DEBUG` ビルドでのみ定義され、nodoc 扱い([shape.c](https://github.com/ruby/ruby/blob/master/shape.c))。シェイプは ivar の挿入順や freeze で変わるメモリ配置であって、意味を表さない |
| Method Table → 能力の登録簿 | A | `define_method`、`instance_methods`、`method_defined?` で足りる。ただし 4.1 開発版では、クラスを変更できるのはそのクラスを作った Ractor だけになる([NEWS](https://github.com/ruby/ruby/blob/master/NEWS.md)) |
| Method Dispatch → 計算・推論・学習済み能力の選択 | A | `method_missing`、`respond_to_missing?`、`prepend` は安定した公開 API。refinement はレキシカルスコープなので、呼び出しごとの動的な切り替えには使えない |
| Singleton Class → オブジェクト単位の能力 | A（永続化と衝突） | 作るのは容易だが、Marshal は `singleton can't be dumped` で失敗した【実測】([marshal.c](https://github.com/ruby/ruby/blob/master/marshal.c)) |
| Module → スキルの汎化 | A | ソースとして保存し、`include` すれば足りる |
| Fiber → 中断と再開 | A（プロセス内に限る） | 1回限り（one-shot）の継続として安定している。CRuby の公開 API には Fiber や VM の状態をシリアライズする手段がない。プロセスをまたぐ再開は、記録からの再実行か、プロセスやメモリのスナップショット（後述の P5。本調査では未検証）による |
| Fiber::Scheduler → 効果処理と決定性 | A（限定的） | フックは IO、sleep、プロセス待ち、DNS、タイムアウト、ブロッキング領域などに固定されている([scheduler.c](https://github.com/ruby/ruby/blob/master/scheduler.c))。スケジューラを設定しても `Time.now` と `rand` は横取りされなかった【実測】。汎用の効果システムではない |
| Ractor → 並列エージェント | B | 4.1 開発版でも「API は experimental」([NEWS](https://github.com/ruby/ruby/blob/master/NEWS.md))。クラスは共有されるので、振る舞いは分離されない。分離を回避するバグの前例もある([#17543](https://redmine.ruby-lang.org/issues/17543?tab=notes)) |
| TracePoint → 監査・経験収集・プロファイリング | A（収集）／C（監査） | 公開 API だが、Ractor ごとに有効になり、`#disable` を防ぐ仕組みがない([trace_point.rb](https://github.com/ruby/ruby/blob/master/trace_point.rb))。同じ VM のコードが `ObjectSpace.each_object(TracePoint)` で TracePoint を見つけて無効化でき、その後の呼び出しは記録されなかった【実測】。改ざん耐性のある監査にはならない |
| ObjectSpace → オブジェクトグラフの解析 | A | 公開 API。ただし 4.1 開発版では Ractor ごとの GC になり、`each_object` は自分の Ractor のオブジェクトしか列挙しない。`_id2ref` は削除された([NEWS](https://github.com/ruby/ruby/blob/master/NEWS.md)) |
| GC → メモリ予算 | C | GC は到達可能性しか知らず、エージェントにとっての重要度を知らない。メモリ予算は wasm や OS の制限で課すもの |
| Write Barrier → 意味的な変更の追跡 | C | 文書に「write barrier がなくても世代別 GC は動く」とあり([extension.rdoc](https://github.com/ruby/ruby/blob/master/doc/extension.rdoc))、保護されないオブジェクトや即値の書き込みは捕捉されない。ivar 代入のトレース提案は未解決のまま([#15854](https://bugs.ruby-lang.org/issues/15854)) |
| Modular GC → エージェントを意識した GC | B（実質 C） | 「experimental で変更されうる」C インタフェース([gc/README.md](https://github.com/ruby/ruby/blob/master/gc/README.md))。参照の書き込みは見えても、意味は持たない |
| YJIT/ZJIT → 学習済みプログラムの高速化 | A（効くが無関係） | 有効にするだけで効くが、Ruby 側の API は統計だけ([zjit.rb](https://github.com/ruby/ruby/blob/master/zjit.rb))。LLM 呼び出しがコストを支配するなら効果は誤差になるが、この「支配する」という前提自体が未計測である |
| ZJIT HIR → プログラム解析 | C | Rust の内部表現。HIR の「effect」は Allocator、Memory、PatchPoint などのコンパイラ用ビット集合で、代数的効果とは関係ない([hir_effect](https://github.com/ruby/ruby/tree/master/zjit/src/hir_effect)) |
| Guard/Deopt → 能力の前提条件と無効化 | C | ガードや脱最適化の判断を観測する Ruby 側のフックはない。発想としては、スキルのガードを Ruby で書けば再現できる（後述） |
| Reflection → 自己観測 | A | 公開 API。ただし、モデルが自発的に使うという証拠は弱い（AppWorld で、解答を返す文書を90%超の試行で目にしながら、利用は7%未満）【プレプリント】([arXiv 2604.17609](https://arxiv.org/abs/2604.17609)) |

集計すると A が13、B が4、C が6 になる。A の13行は、どれも Ruby の普通の公開機能であり、gem で実装でき、CRuby そのものを変える必要がない。B と C の10行は、VM の内部に触れるか、比喩にとどまる。つまり「CRuby そのものをハーネスにする」という枠組みは、実現可能な部分に限ると「Ruby のライブラリとしてのハーネス」と同じものになる。ただし、A の機能（`method_missing`、ブロック、Prism）を使った DSL が Python より効くかどうかは別の問いで、まだ計測されていない。「CRuby 固有の価値がない」とまでは言えない。

## 中心命題は先行例で埋まっており、空白は「インタプリタを耐久実行に載せたとき壊れる部分」に残る

設計書の各テーマを先行例と突き合わせた結果が、下の新規性マップである。「要確認」は、設計レビューが指摘したが、本調査のノートで一次資料を確認していない先行例を指す。

| RAX のテーマ | 既にやっている先行例（格） | RAX に残る空白 |
|---|---|---|
| Cognitive Object Model / Cognitive Method（§5.1、§5.3） | NOOA：オブジェクトがエージェントで、`...` のメソッドを LLM が補完し、型が契約になる【プレプリント】([arXiv](https://arxiv.org/abs/2607.20709))。Omakase：本体のないメソッドをモデルが書く【自己申告】([GitHub](https://github.com/esshka/omakase)) | ほぼない。Ruby の内部 DSL（`cognitive :diagnose do ... end`）が Python の docstring や型より良いかは未計測 |
| Cognitive Dispatch（§5.2） | SkillCompiler のハイブリッド骨格【プレプリント】([arXiv](https://arxiv.org/abs/2610.39508))、HASP【プレプリント】([arXiv](https://arxiv.org/abs/2605.17734))、NOOA と Omakase の LLM フォールバック | 「検証済みスキル → LLM」という順序付きの階層と、各段のガードを明示した選択規則。部分的に空いている |
| Persistent Object Space（§5.4） | NOOA：エージェントのフィールドを版番号つきの `AgentSnapshot`（JSON 化）として InMemory・JSON・SQLite に保存し、別プロセスで復元して未完了のステップから再開する例（`durable_hitl.py`）がある【自己申告】([GitHub](https://github.com/NVIDIA-NeMo/labs-OO-Agents))。Omakase：既定は DB の行からの再構築で、Marshal は非常口【自己申告】。GemStone/MagLev（終了済み。メーリングリストで、クラスの移行と永続化の相性の悪さが指摘されている）([maglev-discussion](https://groups.google.com/g/maglev-discussion/c/KpSuhmX_zo0))。Letta のデータ記憶([Letta](https://docs.letta.com/guides/agents/architectures/memgpt))。ElasticNotebook、Kishu（ノートブック状態の再計算と保存の組み合わせ、要確認） | **データのみの版つき永続化は NOOA が先行している**。LLM が定義したクラスのインスタンスやヒープ全体を、OS スナップショットで同じランタイム版の中に限って持続させる二層構成は、空いている可能性があるが未調査 |
| Semantic Mutation Barrier（§5.5） | CRuby に該当する機構はない（write barrier は不完全、#15854 は未解決）。Harnas の Mutation Event【自己申告】([GitHub](https://github.com/Tedo-ai/harnas)) | 明示的な API を通したイベントソーシングにすれば既存技術で済む |
| Cognitive Effect System（§5.6） | Kawahara と Kameyama の one-shot 効果のコルーチン変換（TFP 2020【査読】、Lua と Ruby のライブラリとして実装）([論文](https://www.logic.cs.tsukuba.ac.jp/~sat/pdf/tfp2020.pdf))、Fiber による効果ライブラリ Ruff([作者の記事](https://dev.to/nymphium/ruff-more-efficient-algebraic-effects-implementation-library-for-ruby-2nhm))、dry-effects、Pangolin（LMPL 2025）([ICFP/SPLASH](https://conf.researchr.org/details/icfp-splash-2025/lmpl-2025-papers/5/Programming-Large-Language-Models-with-Algebraic-Effect-Handlers-and-the-Selection-Mo))、Python の effectful([docs](https://basisresearch.github.io/effectful/llm.html)) | 効果のハンドラを、記録・ポリシー・予算と1つのスタックで合成すること。統合としての新しさにとどまり、サンドボックス内のハンドラは改ざんできる |
| Durable Execution（§5.7） | Temporal（決定的 Fiber スケジューラ + TracePoint による検出 + 履歴の再生）【自己申告】([GitHub](https://github.com/temporalio/sdk-ruby))、DBOS、Cloudflare Workflows([Cloudflare](https://developers.cloudflare.com/agents/agent-class/run-workflows/))、Pydantic AI。Temporal は再生時に「すでに下した決定について新しい計画を求めない」([Temporal blog](https://temporal.io/blog/of-course-you-can-build-dynamic-ai-agents-with-temporal))。NOOA はステップの完了をフィールドに記録して飛ばす方式で、journal は観測用であり、生成コードを記録して再生する仕組みは README とファイル構成からは見当たらない【自己申告】([GitHub](https://github.com/NVIDIA-NeMo/labs-OO-Agents))。Golem Cloud（wasm の任意コードについて、ホスト呼び出しを oplog に記録して再生する、要確認）。Temporal の DSL インタプリタ型ワークフロー（要確認）。Restate、Inngest AgentKit、RubyLLM の「resume across jobs」は未確認 | 調べた範囲（Temporal、DBOS、Cloudflare、LangGraph、Pydantic AI、NOOA）では、LLM が実行中に書き換える制御コードを journal 上の値として扱う例は見つからなかった。ただし、**固定のインタプリタが journal 上のコードを実行する構造は、DSL インタプリタ型ワークフローや Golem と同型**でありうる。空白は「その構成で何が壊れるか」、すなわち乖離の検出、要求ハッシュ付きの冪等性、版をまたぐ再生、敵対的な非決定性に絞る |
| Deterministic Replay（§5.8） | Temporal と DBOS の短絡型再生、LangGraph の再実行型再生([LangGraph](https://docs.langchain.com/oss/python/langgraph/use-time-travel))、State-Transfer Auditing のハッシュ連鎖【プレプリント】([arXiv](https://arxiv.org/abs/2611.23346))、Kobako の `preload`（記録したコードを毎回再生する小さな先行例）【自己申告】([GitHub](https://github.com/elct9620/kobako)) | 生成コードを値として記録したうえで、サンドボックス内の非決定性を潰すか検出したときの再生一致率。非決定性の源は `Time` と `rand` だけでなく、`String#hash` のプロセスごとのシード、`ObjectSpace` の列挙順、finalizer と WeakRef、Thread の交互実行、ENV やロケール、実時間の打ち切り位置に及ぶ（設計レビューの指摘で、個々は未検証）。未計測 |
| Semantic GC（§5.9） | MemGPT/Letta のコンテキスト管理、RLM のメタデータ提示 | ほぼない。GC ではなくコンテキスト管理の問題 |
| Cognitive JIT、Semantic Guard/Deopt、Object-Oriented Learning（§5.10〜5.12） | AWM（ICML 2025【査読】、Mind2Web で相対 +24.6%）([arXiv](https://arxiv.org/abs/2409.07429v1))、Voyager、LILO、DreamCoder、SkillCompiler、HASP、DynaSaur、SkillGuard（ドリフトを契約違反として検出）【プレプリント、要旨未読】([arXiv](https://arxiv.org/html/2605.10990))、利得にもとづく引退【プレプリント、要旨未読】([arXiv](https://arxiv.org/pdf/2610.32322))。ガードのないキャッシュとしての LATM(arXiv 2305.17126、本調査では未読) | **キャッシュしたスキルに実行可能なガードを付け、依存ハッシュで無効化し、失敗時は LLM の計画に戻すこと**。JIT 型の無効化の意味論に結び付けた研究は見つからなかった。ガードの寄与は、ガードのないキャッシュとの比較でしか分離できない |
| Reflective Runtime（§5.13） | Meta-Harness、AHE（トレースからハーネスを改良）【プレプリント】([arXiv](https://arxiv.org/abs/2603.28052), [arXiv](https://arxiv.org/abs/2604.25850))。OO-Harness（ハーネスのクラス階層を継承で進化させる。オブジェクトがエージェントである例ではない）【プレプリント】([arXiv](https://arxiv.org/abs/2610.28380))。モデルはイントロスペクションをあまり使わない([arXiv](https://arxiv.org/abs/2604.17609)) | ほぼない |
| Time-Travel Agent Debugger（§5.14） | LangGraph の time travel、AgentOps([GitHub](https://github.com/agentops-ai/agentops))、Rewind([GitHub](https://github.com/risjai/rewind)) | 耐久性・デバッグ・フォークを1つのログで扱うこと。記録が正しければ自然に得られる |
| Context Compiler（§5.15） | TOON、ISON、GCF（自己申告。独立評価は総じて不利） | Claude のトークナイザで書式を実測すること。研究ではなく工学の課題 |
| Self-Evolving Vocabulary（§5.16） | LILO の AutoDoc、DreamCoder、JIT-Agent | ほぼない |
| §9 の実行時ポリシーと能力 | AgentSpec 2503.18666【査読】、CaMeL（独自インタプリタで来歴ラベルを付け、ツール呼び出しで判定。AgentDojo で、後の版では77%のタスクを証明可能に安全に解き、防御なしは84%。v1 では67%）【プレプリント】([arXiv](https://arxiv.org/abs/2503.18813))、SES/Hardened JS([endo](https://github.com/endojs/endo/blob/HEAD/packages/ses/README.md))。FIDES、Progent、Agents Rule of Two、プロンプト注入対策の設計パターン（2025）は要確認 | オブジェクト能力型の Ruby。Ruby::Box は SES や ShadowRealm より弱く、オブジェクトグラフも能力も分離しない（次節の実測）。反射と C 拡張があるので境界にはならず、推奨しない |
| サンドボックス内の Ruby code mode | Wasm 系（SecurityBox / ruby_llm-code_mode、Kobako、RLM.rb の Wasm）はどれも実行ごとに状態を捨てる。Enclave（mruby、プロセス内、持続あり）【自己申告】([GitHub](https://github.com/rubymonolith/enclave))、Gemlings（fork + Box、持続あり、安全境界なし）【自己申告】([GitHub](https://github.com/khasinski/gemlings)) | **CRuby の完全な意味論 × 強い境界（wasm か OS）× 持続**の組み合わせと、その復元一致率の計測 |
| サンドボックスの決定性とスナップショット | Hermit、DetTrace（OS レベルの決定的コンテナ）、Firecracker の snapshot、gVisor の checkpoint、CRIU、E2B の pause/resume、wasm の燃料と wizer による事前初期化。いずれも要確認で、CRIU については CRuby の調査ノートも未調査と明記している | 未調査。改訂設計の P1 と P5 の実現性を左右する |

全体として、残る空白は**2点と条件付きの1点**に絞られる。第1に、生成コードを journal 上の値として扱う耐久実行のうち、乖離の検出、要求ハッシュ付きの冪等性、版をまたぐ再生、敵対的な非決定性という「既存の耐久実行系にインタプリタを載せたときに壊れる部分」。第2に、実行時ガードと依存ハッシュによる無効化を持つスキル昇格。条件付きの第3は、CRuby を強い境界の中で持続させ、復元の一致率を測ることで、Enclave と Gemlings が弱い境界で同じことをしている以上、境界の強さが条件になる。どれも VM の内部に触れずに取り組める。Golem などの「要確認」の先行例が第1の空白の大半を埋めている可能性は残っており、比較を終えるまでは新規性を主張しない。

## 前段の批判は維持し、実機検証と査読で前提を修正する

### Ruby 4.0.7 の実機検証：Box は定義を分けるが、境界にはならない

§5.2・§5.4・§5.12 は LLM が生成したコードと世界状態を同じヒープに置き、§9 はそれを禁じている。この矛盾は、今回の実測でさらに深まった。Ruby::Box は 4.0 で入った experimental な「定義の分離」機能で([NEWS-4.0.0](https://github.com/ruby/ruby/blob/master/doc/NEWS/NEWS-4.0.0.md))、プロセス起動時に `RUBY_BOX=1` を与えたときだけ、プロセス全体で有効になる([box.c](https://github.com/ruby/ruby/blob/master/box.c))。Ruby 4.0.7 で試した結果は次のとおりである【実測】。Box の中で `String` に足したメソッドは、main から見えなかった。モンキーパッチの分離は働く。しかし、**Box の中のコードが `Ruby::Box.main.eval` を使って main の `Policy.allow?` を再定義し、ホスト側の判定が false から true に変わった**。**Box の中から `ObjectSpace.each_object` でホストのオブジェクトを探し、`@secret` の値 "API_KEY_123" を読み出せた**。Box の中から ENV とファイルシステムにも触れた。一方、`Ruby::Box.root.eval` で `Integer` にメソッドを足しても、main からは見えなかった。ソースの読解から導いた「root box 経由で組み込みクラスを書き換えられる」という推論は、**この形では再現しなかった**ので撤回する。ただし main の書き換えだけで脱出には十分である。

この実測は、ソースと一次資料の記述と一致する。`Ruby::Box.main` と `#eval` は公開されていて呼び出し元の検査がなく、`ObjectSpace` の列挙には box による絞り込みがない([box.c](https://github.com/ruby/ruby/blob/master/box.c), [gc.c](https://github.com/ruby/ruby/blob/master/gc.c))。コア開発者のダイジェストは「Ruby::Box is not built for security」と書き([digest](https://dev.to/ko1/rubybox-digest-introduction-ruby-400-new-feature-3bch))、命名の議論では、セキュリティを連想させるとして「sandbox」という名前が退けられ、「there is little isolation」と述べられた([Misc #21385](https://bugs.ruby-lang.org/issues/21385))。隔離漏れのバグ #22763 も未解決である([#22763](https://bugs.ruby-lang.org/issues/22763))。これで、同じ VM の中に境界がないことの証拠は3つ揃った。TracePoint は同じ VM のコードから無効化でき【実測】、言語内の強制機構だった `$SAFE` は保守できないとして削除され([#16131](https://bugs.ruby-lang.org/issues/16131), [Ruby 3.0.0 リリースノート](https://www.ruby-lang.org/en/news/2020/12/25/ruby-3-0-0-released/))、Box は main を書き換えられる【実測】。4.1 開発版の Ractor のクラス所有権は、ハーネスのクラスを守る強化策になりうるが、非メイン Ractor ではトップレベルのクラスすら定義できず、API も experimental である。結論は変わらない。世界状態は信頼される側に置き、エージェントにはプロキシだけを渡す。「Ruby のオブジェクトモデルこそが世界である」という売り文句は、「エージェントの作業台が Ruby である」まで後退する。

Box を衛生の層として使う案（スキルごと、または巻き戻し点ごとに新しい Box を作る）は、根拠の査読が提案し、設計の査読は初期設計から外すよう求めた。本報告は**初期設計から外す**。理由は4つある。第1に、実測で示したとおり、Box が守れるのは偶発的なモンキーパッチの漏れだけで、改訂設計ではその保護をプロセスまたは wasm インスタンスの境界がすでに担う。第2に、プロセス全体で有効にする必要があり、`rb_funcall` に性能上のペナルティがあると文書に書かれている。数値は 2025年の試作に対する 3〜5% しかなく、現行版では未計測である([#21311](https://bugs.ruby-lang.org/issues/21311))。第3に、YJIT と組み合わせたときの GC クラッシュ（#22762）、Ractor での `require` の誤り（#22750）など、未解決のバグがある([#22762](https://bugs.ruby-lang.org/issues/22762), [#22750](https://bugs.ruby-lang.org/issues/22750))。第4に、C 拡張をランダムな接尾辞の一時ディレクトリにコピーするので、パスが `$LOADED_FEATURES` やバックトレースに現れ、再生の非決定性の源になる([box.c](https://github.com/ruby/ruby/blob/master/box.c))。第一候補を ruby.wasm にした以上、wasm の中で Box が動くかも未確認である。版の違うスキルを並べて読み込む必要が実際に出たときに、Box の有無で A/B 計測したうえで再検討する。

### 比喩の指摘はソースで裏付けたが、「LLM の遅延が支配的」は未計測

Shapes、write barrier、ZJIT HIR、guard/deopt の4つが比喩であることは、前節のとおりソースで確認できた。一方、「LLM の遅延がエージェントのコストを支配するので、JIT は無関係」という主張は、もっともらしいが**どのノートでも計測されていない**。段階0で、実時間を LLM 待ち、サンドボックス内の実行、ブローカー処理に分けて測る。

### 決定性は、サンドボックスの選択と一緒に決まる

Temporal の決定性は、決定的な Fiber スケジューラが Fiber の実行順序を固定し、TracePoint が `Time.now` などの不正な呼び出しを検出して例外にし、そのうえでイベント履歴の再生と、`Temporalio::Workflow.sleep` などの SDK が与える決定的な API と、制約に従うコードとが組み合わさって成り立っている([GitHub](https://github.com/temporalio/sdk-ruby))。前版の「ライブラリ層のフックだけで実現」は過大だったので訂正する。VM パッチが要らないという結論は変わらない。ただし Temporal の検出は協調的なもので、`illegal_call_tracing_disabled` や `durable_scheduler_disabled` という抜け道が文書化されている。しかも今回の実測では、Fiber::Scheduler は `Time.now` も `rand` も横取りしなかった【実測】。Temporal ではワークフローのコードを人が書くのでこれで問題ないが、RAX では敵対的になりうる LLM がコードを書く。決定性の担保を、サンドボックス内のフックに頼ってはならない。

前版はこの結論から「`Time` や `rand` の値はホストが与える」としながら、gVisor や microVM 上の長寿命 CRuby を第一候補にしていた。設計の査読が指摘したとおり、この2つは両立しない。gVisor や microVM の中の CRuby では、時計、乱数のシード、スレッドのプリエンプション、GC のタイミングがゲストのカーネルや libc から直接来るので、ホストが値を与えるにはサンドボックス内のフックか OS レベルの決定化（Hermit、DetTrace。要確認）が要る。wasm（WASI）では、時計と乱数がホストの import になり、燃料による決定的な打ち切りが使え、スレッドもない、と設計の査読は指摘している（ruby.wasm での確認は未了）。SecurityBox はすでに燃料、時間、メモリで実行を制限している([GitHub](https://github.com/juneira/security_box))。決定性の要件で見れば wasm が有利なので、**改訂設計では ruby.wasm の長寿命インスタンス（P1）を第一候補とし、gVisor や microVM（P2）を代替とする**。P2 を選ぶ場合、決定性は best-effort とし、乖離を検出したら fail-stop する。P1 の持続が成り立つかは未検証で、これは段階1（実験 α）で最初に確かめる最大の技術リスクとして扱う。

### 持続名前空間の選択肢は5つあり、どれも未検証

SecurityBox は eval ごとに wasm プロセスを1つ起こし、「残留状態ゼロ」を設計上の売りにしている。ruby_llm-code_mode も「状態を持ち越さない」。RubyLLM 本体も呼び出しごとに空のディレクトリで動く([rubyllm.com](https://rubyllm.com/code-execution/))。持続するものは Enclave と Gemlings にあるが、mruby の方言であるか、境界が fork だけである。選択肢は5つある。(P1) 長寿命の ruby.wasm インスタンスと、線形メモリのスナップショット（未検証）。(P2) gVisor や microVM の中の長寿命 CRuby プロセス（持続は容易だが決定性は best-effort）。(P3) 記録したコードと記録した副作用結果から名前空間を再構築する。(P4) 名前空間に置けるものをデータに限り、ターンごとにチェックポイントする。(P5) OS レベルのプロセス・スナップショット（Firecracker、gVisor の checkpoint、CRIU、E2B 型の pause/resume。いずれも要確認）で、Proc やシングルトンを含むヒープ全体を同じランタイム版の中で保存する。P3 には警告がある。統制のないノートブックの再実行では、結果を再現できたのが4.03%だけだった【査読】([Springer](https://link.springer.com/10.1007/s10664-021-09961-9))。また P4 では、エージェントが定義したクラスやメソッドを戻すには snippet を再実行するしかなく、その snippet はデータの変更や RPC と混ざっているので、回復コストは journal の長さに比例して伸びる。これを打ち切るのが P1 の線形メモリのスナップショットや P5 で、「スナップショット + journal の接尾部」で回復する形になる。

### Omakase と NOOA は、データのみの永続化をすでに選んでいる

Marshal は Proc、シングルトン、Fiber を保存できなかった【実測】。IO と Binding も保存できないとソースから推論できる([marshal.c](https://github.com/ruby/ruby/blob/master/marshal.c))。RAX の §5.12 は「シングルトンでスキルを学び、モジュールへ汎化する」としているが、この学習の最初の段階がそのまま永続化を壊す。前版は「Omakase は Marshal 永続化の限界を示している」と書いたが、これは README と食い違っていた。Omakase は Marshal を途中再開用の「escape hatch」と呼び、既定は DB の行からリクエストごとにエージェントを組み直す方式にしている。生成の途中では再開できず、Subprocess 実行器ではモデルが定義したメソッドは子プロセスとともに消える、と明記している([GitHub](https://github.com/esshka/omakase))。つまり作者自身が Marshal の限界を認めて回避している。NOOA も、フィールドを版つきスナップショットとして保存する方式である([GitHub](https://github.com/NVIDIA-NeMo/labs-OO-Agents))。どちらも、改訂版 RAX の「版をまたぐ永続化はデータのみ」という方針を支える先行例であり、同時にその方針の新規性を消す。LLM が毎ターンクラスを再定義すれば MagLev で問題になったクラスの進化の難しさが日常的に起きる、という点は推論にとどまる。

### NOOA は永続化を持ち、サンドボックスを外部に委ねている

前版は NOOA の耐久実行とサンドボックスを「未確認」としたが、公開リポジトリから確認できた【自己申告】([GitHub](https://github.com/NVIDIA-NeMo/labs-OO-Agents))。状態の永続化については、版番号つきの `AgentSnapshot` と、InMemory、JSON、SQLite のストレージがあり、`durable_hitl.py` は SQLite に保存したフィールドを別プロセスで復元して、未完了のステップから再開する。耐久性は、アプリ側でステップの完了をフィールドに記録して飛ばす方式で、tracing の journal は LLM 呼び出しを観測用に記録するものである。生成コードを記録して再生する仕組みは見当たらなかったが、全文は読んでいない。サンドボックスについては、CodeAct の OS サンドボックス backend（Landlock、seccomp、rlimit）が「owner decision」で削除され、現在はプロセス内で実行し、AST 検査と deny-list は「containment boundary ではない」と明記している。隔離はエージェント全体を外部のコンテナや VM に置いて行う。CodeAct の名前空間は既定で呼び出しごとに新しく、上書きすれば再利用できるが、中断しても巻き戻らない。したがって NOOA に対して RAX が根拠をもって足せるのは、(1) 生成コードを journal 上の値として記録し再生すること、(2) 外部ブローカーによる副作用の仲介と冪等性、(3) ガード付きのスキル昇格、の3点で、どれも言語に依存せず、NOOA を Python で拡張しても実現できる。Ruby 固有と言えるのは (4) `method_missing` やブロックによる語彙だけで、効果は未計測である。設計の査読は NOOA のコードの入手性を未確認としたが、根拠の査読がリポジトリを一次資料として確認しているので、こちらを採る。ただし NOOA を比較に入れる場合は、外部の隔離を他の条件と揃える必要があり、移植の質が結果を左右するので、初回実験からは外す（後述）。

### 証拠と範囲の指摘も、範囲を正して維持する

コードを行動にする利点についての前版の記述は、1つのモデルの値を一般化していた。CodeAct 論文の API-Bank（単発の呼び出し）の表では、gpt-4-1106-preview で JSON が 82.7%、CodeAct が 76.7% と JSON が上回ったが、**17モデル中12モデルでは CodeAct が JSON を上回っており**、JSON が勝ったのは一部のクローズドモデルだけだった【査読】([arXiv HTML](https://arxiv.org/html/2402.01030v4))。「単発課題では JSON が CodeAct 以上」は既知の傾向ではないので、訂正する。持続性についても、前版の「モデルが持続を前提にしている場合だけ効く」は1つの研究からの一般化だった。持続を前提に微調整した Qwen3-8B を非持続の環境で動かすと、最適値に対する達成率が 0.77 から 0.61 に落ちた（80回上限）【プレプリント】([arXiv](https://arxiv.org/abs/2603.01209))。言えるのは、学習時と実行時の契約が食い違うと大きく落ちうる、というところまでである。RLM の利得の大半は REPL 自体から来ている([arXiv](https://arxiv.org/abs/2512.24601))。主要な指標がないという範囲の問題も、そのまま残っている。

## 改訂版RAX設計

### 改訂後の主張

RAX は「CRuby そのものをハーネスにする」構想ではない。**言語に依存しない、信頼される制御平面**と、**それに統治されるサンドボックス化した作業台**の組み合わせであり、Ruby はその作業台の第一候補にすぎない。制御平面は、副作用のブローカー、唯一の正本である追記専用の journal、その射影であるデータストア、スキルの登録簿からなる。検証する仮説は5つに分ける。**H1a（コスト）**：言語（Ruby / Python）× 持続（あり / なし）の 2×2 で、制御平面をすべての条件で共通にしたとき、持続が成功1件あたりの総コストを下げるか、Ruby が Python に対して事前に登録したマージンの範囲で同等以上か。**H1b（安全性の性質）**：再生の乖離を必ず検出し、検出後は新たな取り消せない副作用を出さない。副作用は分類ごとの性質を満たし、結果不明は必ず検出して報告する。**H1c（オーバーヘッド）**：ブローカーと journal によるコスト増が、事前に登録した上限以内に収まる。**H2（スキル昇格）**：ガードと依存ハッシュ付きのスキル昇格が、昇格なしとガードのないキャッシュの両方に対して、反復課題のコストと失敗率を下げる。**H3（Ruby の DSL）**：言語以外を同一にしたとき、`method_missing` プロキシやブロックといった DSL の要素が、構文エラー率、実行時エラー率、snippet のトークン数、自己修正率を改善する。前版は「正確な再生」と「取り消せない副作用の二重実行ゼロ」を保証するとしていたが、前者は 95% の閾値と矛盾し、後者は一般には達成できないので、どちらも H1b の安全性の性質に置き換えた。VM の内部機構は、どの主張の根拠にも使わない。

### 残す・変える・捨てるテーマ

| テーマ | 判定 | 理由 |
|---|---|---|
| Cognitive Object Model / Cognitive Method | 変える | エージェント側の DSL としてだけ残す（`accepts/returns/effects/verify`）。新規性は主張しない（NOOA と Omakase が先行）。効き目は H3 で測る。DSL の中の入れ子の LLM 呼び出しは `llm.complete` というブローカーの副作用とし、予算に算入して出力を journal に記録する |
| Cognitive Dispatch | 変える | `method_missing` 型のスタブで、スキル → LLM の2段に絞る。refinement と VM のディスパッチは使わない |
| Persistent Object Space | 変える | 正本は journal とし、データストアはその射影にする（論理 ID とデータのみ）。版をまたぐ永続化はデータのみ（NOOA と Omakase と同じ方向で、新規性はない）。同じランタイム版の中でのヒープ全体の持続（P1 のスナップショットまたは P5）は、二層構成の代替案として段階5で評価する |
| Semantic Mutation Barrier | 変える | write barrier の比喩をやめ、プロキシ経由の明示的な変更イベントにする |
| Cognitive Effect System | 捨てる（初期設計から） | サンドボックス内の Fiber ハンドラは改ざんでき、測定できる寄与がなく、Fiber はシリアライズできないのでスナップショットと再生を複雑にする。強制はすべてブローカーで行う |
| Durable Execution / Deterministic Replay | 残す（中核） | 生成コードを journal 上の値として扱う。再生の契約は、回復（短絡型、乖離したら fail-stop）、監査（完全一致を要件とする）、フォーク（反実仮想の再実行）の3つに分ける。冪等性キーは「ワークフロー ID + 論理ステップ + 正規化した要求ペイロードのハッシュ」とし、再利用時に journal の要求と照合して、不一致なら乖離として fail-stop する。前版の「ワークフロー ID + ステップ番号」（出典は権威のないブログ）は、乖離時に別の要求のキャッシュ結果を返すので捨てる |
| Semantic GC | 捨てる（GC として） | GC の問題ではない。コンテキストの組み立て規則として扱い、運用上のバックログに移す |
| Cognitive JIT（L0〜L3） | 変える | 「JIT」という名前をやめ、スキル昇格（H2）にする。ガード、依存ハッシュによる無効化、利得にもとづく引退、来歴と汚染ラベルによる昇格の制限を付ける |
| L4 YJIT/ZJIT ネイティブ化 | 捨てる | 効果は自動で得られ、エージェントのコストとは無関係（段階0の計測で確認する） |
| Semantic Guard / Deopt | 残す（性能の最適化として） | Ruby で書いた前提条件の検査と、LLM へのフォールバックにする。ガードはサンドボックス内で評価されるので改ざんでき、安全機構ではない。安全はブローカーだけに頼る |
| Object-Oriented Learning（singleton → module → class） | 変える | singleton の段階を省き、スキルはソースのモジュールとして登録簿に入れる |
| Reflective Runtime | 捨てる（経験収集として） | サンドボックス内の TracePoint や Prism で集めた記録は信頼できない。スキルを採掘する入力には journal を使う。Prism は制御平面の側での静的解析に限って使う |
| Time-Travel Debugger | 残す（副産物） | journal のフォークで自然に得られる。独自の機構は作らない |
| Context Compiler | 保留（バックログ） | 既定は minify した JSON。TOON などの書式は、計測を通ったものだけを使う。研究計画からは外す |
| Self-Evolving Vocabulary | 保留（バックログ） | H2 の結果を見てから判断する |
| Ruby::Box | 捨てる（初期設計から） | 実測で境界にならないことを確かめた。衛生の利点はプロセスや wasm の境界が担い、バグと非決定性の源を持ち込む。複数版のスキルが必要になったら再検討する |
| Shapes、Write Barrier、Modular GC、ZJIT HIR の再利用、VM パッチ、Ractor による多エージェント | 捨てる | 比喩であるか experimental で、主要な指標に寄与しない |

### 改訂後のアーキテクチャ

状態の正本は journal だけである。データストアは journal の射影、サンドボックスの名前空間は journal から導出したキャッシュであり、障害の後は常に journal を正とする。チェックポイントは制御平面がバイト列のまま保管し、ハッシュも制御平面が計算する。信頼されないデータを制御平面で `Marshal.load` するとガジェット連鎖による任意コード実行の危険があるので、チェックポイントはサンドボックスの中でしか展開しない。制御平面が中身を解釈する必要がある値は、スキーマ付きの JSON で受け取る。journal のヘッダにはランタイムのイメージ digest とロックファイルを、各 RPC とスキル呼び出しにはポリシーとスキルの版のハッシュを記録する。再生では記録された版を固定し、版を上げるときは Temporal の patching に当たるエポックの切り替えとして扱う。ポリシーは新たに出る副作用にだけ最新版を適用し、「今のポリシーなら許されたか」は監査用の反実仮想として別に扱う。

```
┌───────────── 信頼される制御平面（言語非依存・エージェントから到達不能） ─────────────┐
│ LLM ループ / 終了プロトコル / 予算（トークン・燃料・RPC 回数・journal 容量・費用）    │
│ Journal（唯一の正本）: 追記専用・ハッシュ連鎖（暗号文/コミットメントに対して）       │
│   生成コード, RPC 要求/応答, 時計/乱数の値, ランタイム digest, ポリシー/スキル版   │
│   機微な値は暗号化した別ストアに置き、journal には鍵の参照（crypto-shredding）   │
│ Effect Broker: 型付きスキーマ検証・正規化 → policy(AgentSpec 型) → セッション      │
│   汚染ラベルで egress 権限を制限 → egress は人の承認か宛先・内容ポリシー          │
│   → 冪等性キー = WF ID + 論理ステップ + 要求ハッシュ（不一致なら fail-stop）     │
│   → 副作用の分類（冪等キー対応 / 照会可能 / どちらも不可 = 結果不明は人へ）        │
│   → 正規化済み要求そのものを実行（TOCTOU 回避）→ 応答から資格情報を除去         │
│ Data Store: journal の射影（論理 ID はセッション束縛の推測不能ハンドル）         │
│ Checkpoint Store: 不透明なバイト列 + 制御平面で計算したハッシュ（展開しない）     │
│ Skill Registry: ソース + テスト + ガード + 依存ハッシュ + 利得 + 来歴/汚染/テナント │
│ Context Assembler: 値のメタデータは journal から制御平面が計算、長さで切り詰め     │
└────────────▲─────────────────────────────────┬────────────────────────────┘
             │ capability RPC（ハンドル + 型付き引数）       │ snippet + 決定的入力
┌────────────┴─────────────────────────────────▼────────────────────────────┐
│ エージェント平面: 第一候補 ruby.wasm 長寿命インスタンス（時計・乱数は import、     │
│ 燃料で決定的に打ち切り、線形メモリのスナップショット）。代替 gVisor/microVM 内の    │
│ 長寿命 CRuby（決定性は best-effort、乖離検出で fail-stop）                    │
│ 持続名前空間 = journal から導出したキャッシュ / スタブ・プロキシ（method_missing） │
│ 昇格済みスキルのモジュール（ここで評価するガードは性能目的）                     │
│ ネットワーク・FS・資格情報なし。Ruby::Box は使わない                            │
└──────────────────────────────────────────────────────────────────────────┘
```

細粒度の情報フロー制御（値ごとの来歴ラベル）は、**意図的に先送りする**。持続名前空間は信頼されない Ruby のヒープにあるので、CaMeL のように値の粒度で来歴を追うことはできない。AgentSpec 型の規則は要求の構文しか見ないので、読んだ秘密を許可済みの宛先に送る、検索クエリや URL に符号化する、といった許可済みの経路を通る流出は区別できない。その穴は粗い粒度の対策で塞ぐ。信頼されないデータ（ツールの応答や外部の文書）を読んだセッションには汚染ラベルを付け、外部へ送る副作用の権限を下げる。外部へ送る副作用は、人の承認か、宛先と内容のポリシーを必須にする。汚染されたセッションから生まれたスキルは昇格させないか、レビューを必須にし、スキルはテナント単位で区切り、ソースのリテラル値はパラメータ化する。昇格したスキルも、これまでどおりサンドボックスとブローカーの下で実行する。これらの効き目は AgentDojo の攻撃成功率で測る。FIDES、Progent、Agents Rule of Two などの先行例（要確認）は、先送りした細粒度の設計を再開するときに比較する。

### 本当に新しいものと、再利用するもの

再利用するものは多い。記録と短絡型の再生は Temporal と DBOS から、ハッシュ連鎖の記録は State-Transfer Auditing から、イベントログと射影のデータモデルは Harnas から借りる。ポリシー規則は AgentSpec から、ブローカーの位置付けは CaMeL から、サンドボックスと host RPC と燃料による制限は SecurityBox から取る。データのみの版つき永続化は NOOA と Omakase が先行している。スキル昇格の工程は AWM、SkillCompiler、HASP、SkillGuard から、エージェント側の DSL は NOOA と Omakase から学ぶ。新しいと主張できるのは**2点と条件付きの1点**だけである。1点目は、**LLM が実行中に書いた制御コードを journal 上の値として扱う耐久実行で、乖離の検出、要求ハッシュ付きの冪等性、版をまたぐ再生、敵対的な非決定性を扱うこと**。これは「既存の耐久実行系にインタプリタを載せたときに何が壊れるか」という問いとして立てる。Golem のような、wasm の任意コードのホスト呼び出しを記録して再生する製品（要確認）にインタプリタを載せれば、大半が既製品で得られる可能性があり、その比較が済むまでは新規性を主張しない。2点目は、**キャッシュしたスキルに実行可能なガードと依存ハッシュによる無効化を付け、失敗時に LLM の計画へ戻す昇格系**で、ガードの寄与はガードのないキャッシュとの比較で示す。条件付きの3点目は、**CRuby の完全な意味論を強い境界の中で持続させ、その復元の一致率を測ること**で、弱い境界での持続は Enclave と Gemlings がすでに実現している。Ruby 固有の貢献は H3 で測る対象であり、それ自体はまだ仮説にすぎない。

### 段階計画と反証可能な終了条件

閾値、マージン、検定の方法、データ分割は、実験の前に登録する。具体的な値は利用者が決める事項で、本報告では数を提案しない。ドリフトや敵対的な非決定性のテストケースは、実装者と別の人が作り、開発中は見せない。研究計画から外したもの（データストアの拡張、Context Compiler、Self-Evolving Vocabulary、ネイティブ統合や VM 変更）は、運用上のバックログに移した。

| 段階 | 内容 | 終了条件（満たさなければ中止または方針変更） |
|---|---|---|
| 0 | 共通ハーネスとベースラインを作り、作業台をプラグインにする（Ruby と Python を最初から両方載せる）。実時間の内訳（LLM 待ち、サンドボックス内実行、ブローカー処理）とトークンの種別ごとの内訳を測る | ハーネスの妥当性は、公開された構成（同じモデル、同じベンチマーク）で、公開された数値を事前に決めた許容範囲で再現できるかで判定する。再現できなければハーネスに欠陥がある。最新モデルで多ツール課題の CodeAct > JSON や単発課題の差が出るかは、合否に使わず観測結果として報告する |
| 1（実験 α） | 制御平面（ブローカー、journal、副作用の分類、冪等性キー）と、P1 の持続の実現性。LLM の評価も比較対象も要らない | (a) 独立に作った敵対的な非決定性テスト集（`rand`、`Time`、Thread、finalizer、`ObjectSpace` の走査、`String#hash`、実時間の打ち切り、ENV やパスの参照）のすべてを乖離として検出し、検出後に新たな取り消せない副作用を出さないこと。一致率だけでは合格にしない。(b) ブローカーのクラッシュ点（外部コミットの前、コミットと journal 書き込みの間、書き込みの後）× 副作用の3分類を網羅し、冪等キー対応は重複なし、照会可能は照会で突き合わせ、どちらも不可は必ず「結果不明」として検出・報告すること。(c) 要求ハッシュが一致しない冪等性キーの再利用を注入したとき、すべて fail-stop すること。(d) ruby.wasm の長寿命インスタンスが eval をまたいで名前空間を保ち、スナップショットから復元できること。できなければ P2 に切り替え、決定性を best-effort とすることを利用者に諮る |
| 2（実験 β） | 言語 × 持続の 2×2（制御平面は共通）を、状態を持つ1つのベンチマークで測る。外部の参照点としてベンダーの code mode を1つ加える。同時に AgentDojo で、汚染ラベルと egress 承認を入れた構成の攻撃成功率を測る | 事前の検出力計算で課題数とシード数を決め、足りなければベンチマークを替える。持続の効果（H1a）は、持続ありが成功1件あたりの総コストを下げ、成功率が非劣性マージン内であること。言語の効果は、Ruby と Python の差を事前登録した同等性マージンで TOST により検定し、Ruby が非劣性を示せなければ、Ruby を前提にする判断（利用者への問い1）を見直す。H1c は、制御平面によるコスト増が事前登録の上限以内であること。AgentDojo の攻撃成功率は事前登録の上限以下であること |
| 3 | スキル昇格（H2）。比較対象は昇格なしと、ガードのないキャッシュ（LATM 型） | 既存ベンチマークの同種課題を時系列に並べた反復課題で、作者と独立した分割において、昇格ありが両比較対象より成功1件あたりのコストを下げ、失敗率を上げないこと。独立に作ったドリフトを注入したとき、ガードが誤ったスキルを検出してフォールバックする割合が閾値以上であること（非敵対的な条件での性能値として報告し、安全性はブローカーで別に評価する） |
| 4 | Ruby の DSL（H3）。段階2で Ruby が非劣性を示した場合にだけ着手する | 言語以外を同一にし、DSL の要素を1つずつ外すアブレーションで、複数のモデルにわたって、構文エラー率、実行時エラー率、snippet のトークン数、自己修正率の少なくとも1つが事前登録したマージンを超えて改善すること。プロンプト調整の予算はすべての条件で同じにする |
| 5 | 二層の持続（同じランタイム版の中でヒープ全体を持続させる P1 のスナップショットまたは P5）。段階2で回復コストが journal の長さとともに伸びることが観測された場合にだけ着手する | 「スナップショット + journal の接尾部」による回復が、P4 + P3 より回復コストを下げ、乖離の検出（段階1の性質）を保つこと |

主要指標は、**全試行の総コスト ÷ 成功数**とする。失敗した試行のコストも分子に含め、成功率については非劣性マージンを制約として併記する。成功が0件の条件は、指標を定義できないものとして別に報告する。トークンは入力、キャッシュ読み、キャッシュ書き、出力の種別ごとに生の値で報告し、コストは固定した価格表で計算する。サンドボックスの計算費用も固定の単価で換算する。プロンプトキャッシュの設計は、すべての条件で同じ方針にそろえる。

### 最小の初回実験は α と β に分ける

前版の初回実験は、5つの比較対象、3つの課題群、複数のシード、5種類の故障注入、レッドチームを1つに詰め込んでおり、段階 0〜2 全体に相当した。これを、情報量の大きい2つに分ける。**実験 α** は、新規性の1点目と条件付きの3点目に伴う技術リスクを潰す。台本化した snippet で、敵対的な非決定性テスト集とブローカーのクラッシュ点を網羅し、乖離を検出できるか、冪等性キーが安定しているか、ruby.wasm の長寿命インスタンスが持続と復元に耐えるかを確かめる。LLM の評価は要らない。故障注入は、サンドボックスの kill（ブローカーが外にあるので自明に安全な対照として残す）、ブローカーのクラッシュ点の網羅、LLM のタイムアウト、ツールの 5xx、要求ハッシュの不一致の注入とする。**実験 β** は、言語 × 持続の 2×2 を、状態を持つ1つのベンチマークで測る。前版の M3ToolEval 型と API-Bank 型の課題は短く、セッションをまたぐ状態の再利用や長いセッションの回復を要しないので、持続と耐久性という H1 の中心を試せない。候補は、状態を持ち方針の順守が要る τ/τ²-bench、同じ種類のシナリオが繰り返し現れる AppWorld、データ分析系の DABStep や InfiAgent-DABench である（いずれも要確認）。β では、長いセッションの途中で作業台をクラッシュさせて回復させる課題と、セッションをまたいで前の結果を再利用する課題を、ベンチマークの上に明示的に設ける。注入耐性は AgentDojo で測る。NOOA、レッドチーム、スキル昇格は、α と β の後に回す。NOOA は、外部の隔離を揃えられ、移植コストが小さい場合に限り、副次的な比較対象として加える。

### Ruby 本体への上流化候補

精査に耐える候補は少ない。CRuby コアに出す価値があるのは、ivar 代入のトレース（#15854、性能面の懸念が出たまま未解決）くらいである([#15854](https://bugs.ruby-lang.org/issues/15854))。これも協調的な観測の改善にすぎず、安全性には寄与しない。Ruby::Box を能力の境界にする提案は、コアの方針（命名の議論、「not built for security」）と逆向きなので候補にならない。有望なのは ruby.wasm の側である。独自の host import を拡張する方法の文書化と、長寿命インスタンスの線形メモリのスナップショット・復元の支援は、第一候補の P1 の成否を左右する。ただし、どちらも実験 α で必要性を示してからにする。Fiber のシリアライズ、VM のスナップショット、Modular GC や JIT への意味的なフックは、提案自体が見当たらないうえ、RAX の主要指標にも効かない。§12 の上流化構想の大半は撤回するべきである。

### 利用者に決めてほしいこと

9点について判断を仰ぎたい。第1に、**Ruby を前提にするのか、それとも言語非依存の制御平面を作り、Ruby はその最初の作業台と位置付けるのか**。実験 β の 2×2 は、この判断のための実験として設計した。第2に、作業台の軸を「持続の容易さ（gVisor/microVM）」と「決定性の担保（ruby.wasm）」のどちらに置くか。本報告は ruby.wasm を第一候補としたが、α で持続が成り立たなければ、決定性を best-effort とする P2 を受け入れるかを決める必要がある。第3に、永続化を「データのみ + journal からの再構築」に限るか、同じランタイム版の中でのヒープ全体の持続（二層構成）まで狙うか。第4に、NOOA や Golem と競合するのか、その上に乗るのか。とくに Golem の上にインタプリタを載せる構成は、自作の制御平面を大きく減らしうる。第5に、主要指標を「全試行の総コスト ÷ 成功数」とすることと、成功率の非劣性マージン、Ruby と Python の同等性マージン、制御平面のオーバーヘッドの上限、AgentDojo の攻撃成功率の上限の値。第6に、照会も冪等キーもできない取り消せない副作用（SMTP など）を、人の承認つきで許すか、禁止するか。第7に、細粒度の情報フロー制御を先送りし、粗いセッションラベルと egress の承認で代えることを受け入れるか。第8に、journal のデータモデルを Harnas の仕様に合わせるか、独自にするか。第9に、対象とするタスク領域、ベンチマーク、使用するモデルを何にするか。

## Conclusion

この見直しで分かったのは、設計書の弱点が「存在しないものを引用した」ことではなく、**「存在するものを、それが果たさない役割に割り当てた」**ことだという点である。write barrier は意味を追跡せず、Shapes は知識を表さず、TracePoint は同じ VM のコードに止められ、Ruby::Box はホストのポリシーを書き換えられ、Fiber は永続化できず、JIT-Agent は JIT ではない。そして査読を経ると、同じ型の誤りが改訂版の側にも残っていたことが分かった。gVisor を選びながらホストが時計を与えると書き、ステップ番号だけの冪等性キーで安全を語り、単発課題の1モデルの値を「既知の傾向」として合否基準にしていた。言語機構を外していった後に残るのは、「LLM が自分で書き換える制御コードを、外部の journal とブローカーで統治する」という言語に依存しない問題であり、その難所は再生の一致率ではなく、**乖離したときに黙って間違えないこと**にある。

したがって、RAX の価値は「Ruby でなければできないこと」ではなく、「この統治の問題で、どこが壊れるかを最初に計測して示すこと」で決まる。実験 α は LLM を1回も呼ばずに、その問いの半分に答えられる。Ruby の役割は、実験 β と段階4で Python に対して非劣性と DSL の効き目を示せるかを問われる対象に変わる。Ruby の優位が出なくても、ブローカー、journal、乖離検出、スキル昇格という資産は、どの言語の作業台にも載せ替えられる。

## 査読対応表

二つの査読を「根拠」（review_evidence.md、根拠精度の査読）と「設計」（review_design.md、設計健全性の査読）と呼ぶ。両者または調査ノートが食い違った箇所では、査読者が一次資料で確かめた側と、実機の結果を優先した。具体的には、NOOA のコード入手性は根拠 A2 の一次資料確認を設計 C3 の「未確認」より優先し、root box 経由の組み込みクラスの書き換えは根拠 C1 と ruby_box.md の推論より Ruby 4.0.7 の実測（再現せず）を優先し、Ruby::Box の扱いは根拠 C2・C4（衛生の層として残す）と設計 G1（外す）のうち、実測と第一候補の変更を踏まえて設計 G1 を採った。

| 指摘 ID | 重大度 | 対応 | 箇所と理由 |
|---|---|---|---|
| 根拠 A1 | critical | 修正 | 「証拠と範囲の指摘も…」節で、82.7% と 76.7% を gpt-4-1106-preview の値と明記し、17モデル中12モデルで CodeAct が上回ったと訂正。段階0の終了条件を、公開構成での公開値の再現に変え、単発課題の差は観測結果に格下げ（設計 D1 と合わせた） |
| 根拠 A2 | critical | 修正 | 「NOOA は永続化を持ち…」節を一次資料の事実に置き換え。新規性マップの Persistent Object Space 行と Durable Execution 行に NOOA を追加し、データのみの版つき永続化の新規性を取り下げ。NOOA を比較に入れるなら外部の隔離を揃えると明記 |
| 根拠 A3 | major | 修正 | Ruby 表に Enclave を追加、Gemlings の行を修正。新規性マップの code mode 行と BLUF・新規性の節で、空白を「CRuby × 強い境界 × 持続」に狭めた。Kobako の `preload` を P3 の小さな先行例として追加 |
| 根拠 A4 | major | 修正 | Ruby 表の Omakase 行と「Omakase と NOOA は…」節を、Marshal は escape hatch、既定は DB の行からの再構築、と書き換え。「毎ターンクラスを再定義」は推論と明記 |
| 根拠 A5 | major | 修正 | §4 表の Fiber 行と持続名前空間の節で、「CRuby の公開 API には手段がない」と限定し、OS やメモリのスナップショット（P5、未検証）を併記 |
| 根拠 A6 | major | 修正 | Durable Execution 行で「本当に空いている」の太字を外し、調べた範囲を列挙、Restate・Inngest・RubyLLM の resume を未確認と明記。設計 A6・F1 と合わせて空白を再定義 |
| 根拠 A7 | major | 修正 | 「決定性は、サンドボックスの選択と一緒に決まる」節、Ruby 表の Temporal 行、新規性マップで、スケジューラ（順序）・TracePoint（検出）・履歴の再生・決定的 API の組み合わせと訂正 |
| 根拠 A8 | major | 修正 | BLUF、新規性マップの総括、「本当に新しいもの」の3か所を「2点と条件付きの1点」に統一 |
| 根拠 B1 | major | 修正 | 「証拠と範囲の指摘も…」節で、Qwen3-8B の微調整実験と明記し、「契約の不一致で大きく落ちうる」までに弱めた |
| 根拠 B2 | major | 修正 | Ruby 表の直後の段落で、「前段の調査で見つからず、今回も反証は出なかった」に変更 |
| 根拠 C1 | major | 修正（一部は実測で却下） | 「Ruby 4.0.7 の実機検証」節に、main の書き換え、ObjectSpace による秘密の読み出し、ENV とファイルへの到達、コア開発者の発言、#22763 を追加。「root box から組み込みを書き換えられる」は実測で再現しなかったので採らず、撤回と明記 |
| 根拠 C2 | major | 修正（Box を外す判断に吸収） | Box の費用と危険（起動時のみ・プロセス全体、`rb_funcall` のペナルティ、#22762・#22750、拡張パスのランダム化）を、初期設計から外す理由として記述。A/B 計測は、複数版のスキルが必要になった時点の再検討条件にした |
| 根拠 D1 | major | 修正 | §4 の見出しを「VM の内部に触れずに使えるのは13行で、どれも普通の公開 API」に変更し、「CRuby 固有の価値がない」とまでは言えないと追記 |
| 設計 A1 | critical | 修正 | 「決定性は、サンドボックスの選択と一緒に決まる」節とアーキテクチャ図で、第一候補を ruby.wasm の長寿命インスタンス（P1）に変更。P2 を選ぶ場合は best-effort + 乖離時 fail-stop と明記。利用者への問い2を「持続の容易さ vs 決定性の担保」に変更 |
| 設計 A2 | major | 修正 | H1 から「保証」を外し H1b の安全性の性質に。再生の契約を回復・監査・フォークに分けた。95% の例示閾値は削除 |
| 設計 A3 | major | 修正 | 「改訂後のアーキテクチャ」で、正本は journal、データストアは射影、名前空間は導出キャッシュ、チェックポイントは制御平面が保管しハッシュを計算、と明記。チェックポイントと journal の等価性を検証する具体的な手順は未設計として残る |
| 設計 A4 | major | 修正 | H1 を H1a（言語 × 持続の 2×2、制御平面共通）、H1b、H1c に分割。「Python 持続作業台 + 同じ制御平面」を β の必須セルにした |
| 設計 A6 | major | 修正 | 新規性の1点目を「既存の耐久実行系にインタプリタを載せたときに壊れる部分」に絞り直し、DSL インタプリタ型ワークフローと Golem（要確認）との同型性を明記。Golem を新規性マップと利用者への問い4に追加 |
| 設計 B1 | major | 修正 | Deterministic Replay 行の非決定性の一覧を差し替え（ハッシュ順を外し、`String#hash`、ObjectSpace、finalizer、Thread、ENV、打ち切り位置を追加。個々は未検証と明記）。燃料による決定的な打ち切りを第一候補の性質とし、敵対的な非決定性テスト集を段階1の条件に入れた |
| 設計 B2 | major | 修正 | 持続名前空間の節に、P4 の回復コストが journal 長に比例する点と P5 を追加。「スナップショット + journal の接尾部」を段階5に置いた。ElasticNotebook・Kishu は要確認として新規性マップに追加 |
| 設計 B3 | major | 修正 | アーキテクチャの段落に、ランタイム digest とロック、ポリシーとスキルの版の記録、版の固定、エポックの切り替え、ポリシーは新しい副作用にだけ適用、を追加 |
| 設計 B4 | critical | 修正 | 冪等性キーを「WF ID + 論理ステップ + 正規化した要求ペイロードのハッシュ」に変更し、不一致は fail-stop。段階1の条件 (c) に注入試験を追加 |
| 設計 B5 | critical | 修正 | 「二重実行ゼロ」を撤回。副作用の3分類と、ブローカーの3つのクラッシュ点の網羅を段階1の条件 (b) にした。どちらも不可の副作用の扱いを利用者への問い6にした |
| 設計 B6 | major | 修正 | 段階1の「要求列が100%一致」を、独立に作った敵対的テスト集のすべてを乖離として検出する条件に置き換えた |
| 設計 B7 | major | 修正 | アーキテクチャ図に、機微な値の別ストア化と crypto-shredding、暗号文またはコミットメントへのハッシュ連鎖、応答からの資格情報の除去を追加 |
| 設計 C1 | major | 修正 | 主要指標を「全試行の総コスト ÷ 成功数」と定義し、成功率の非劣性マージン、種別ごとの生のトークン、固定の価格表と計算単価、共通のキャッシュ方針を明記 |
| 設計 C2 | major | 修正 | 段階2で、事前登録の同等性マージンと TOST、事前の検出力計算を必須にした。M3ToolEval の課題数（約80）は要確認の記憶なので数として載せなかった |
| 設計 C3 | major | 修正（一部却下） | 最強のベースラインを「同じ制御平面 + Python 持続作業台」とし、NOOA を初回実験から外して条件付きの副次比較にした。ベンダーの code mode を外部の参照点として β に追加。NOOA のコード入手性が未確認という部分は、根拠 A2 の一次資料確認により却下 |
| 設計 C4 | major | 修正 | 実験 β の課題を、状態を持つベンチマーク（τ/τ²-bench、AppWorld、DABStep など、要確認）に変え、途中クラッシュからの回復とセッションをまたぐ再利用を明示的に設ける形にした。反復課題は既存ベンチマークを時系列に並べ、独立の分割で評価 |
| 設計 C5 | major | 修正 | H3 と段階4を新設（言語以外同一、DSL 要素のアブレーション、複数モデル、プロンプト調整予算の均等化）。MultiPL-E の傾向は要確認なので数を載せなかった |
| 設計 D1 | major | 修正 | 根拠 A1 と合わせて段階0の終了条件を変更 |
| 設計 D3 | major | 修正 | 「最小の初回実験は α と β に分ける」節で分割し、NOOA・レッドチーム・スキル昇格を後に回した |
| 設計 E1 | critical | 修正 | 細粒度の情報フロー制御を意図的に先送りすると明記し、粗いセッション汚染ラベル、egress の承認または宛先・内容ポリシー、AgentDojo での攻撃成功率の測定（段階2の条件）を追加。利用者への問い7にした |
| 設計 E2 | major | 修正 | アーキテクチャ図に、セッション束縛の推測不能ハンドル、型付きスキーマと正規化、正規化済み要求の実行（TOCTOU 回避）、資格情報の除去を追加。macaroon 型の権限縮小は具体化していない |
| 設計 E3 | major | 修正 | スキルの来歴・汚染ラベル・テナントを登録簿に持たせ、汚染セッション由来のスキルは昇格させないかレビュー必須、リテラルのパラメータ化、昇格後もサンドボックスとブローカーの下で実行、と明記 |
| 設計 E4 | major | 修正 | Semantic Guard 行と段階3で、ガードは性能の最適化であり安全機構ではないと明記し、検出率は非敵対的条件での性能値として報告するとした |
| 設計 E7 | major | 修正 | チェックポイントは制御平面で展開せず、バイト列のまま保管・ハッシュ化し、解釈が要る値はスキーマ付き JSON で受けるとした |
| 設計 F1 | major | 修正（要確認のまま反映） | Golem、ElasticNotebook、Kishu、Restate を新規性マップに「要確認」として追加し、新規性の主張を比較待ちに弱めた。ipyflow・nbsafety・Azure Durable Entities・Orleans は、ノートに裏付けがなく本報告の判断を左右しないので記載を見送った |
| 設計 F2 | major | 修正（要確認のまま反映） | Hermit、DetTrace、Firecracker、gVisor checkpoint、CRIU、E2B、wizer を新規性マップの新しい行と P5 に「要確認」として追加 |
| 設計 F3 | major | 修正（要確認のまま反映） | FIDES、Progent、Agents Rule of Two、設計パターン論文を §9 行とアーキテクチャの段落に「要確認」として追加。AgentDojo は測定に採用 |
| 設計 G2 | major | 修正 | wasm を第一候補に格上げ（設計 A1）。ヒープ全体の持続は、同じランタイム版の中に限る二層構成の代替案として段階5と利用者への問い3に入れた |

軽微な指摘は、手間の小さいものをすべて反映した。根拠側では、TOON を「総じて不利」として 2601.12014 を追加（B3）、RLM の「コンパクション方式に対して」（B4）、DSPy を ICLR 2024、Voyager を TMLR 2024（研究室ページ）（B5）、AHE の文言（B6）、見出しから「9件」を削除（B7）、スター数の段落の対象を限定し Enclave を表に追加（B8）、MagLev の「開発者自身」を弱めた（B9）、dry-effects の誤リンクを外し TFP 2020 と Ruff を分けて記述（B10）、SkillGuard と利得の引退に【プレプリント、要旨未読】（B11）、OO-Harness を Reflective Runtime 行へ移動（B12）、4.1 を「開発版」と明記（B13）、`$SAFE` に 3.0.0 のリリースノートを併記（B14）、CaMeL の 67% と 77%（B15）、Marshal の Proc・シングルトン・Fiber を【実測】、Binding と IO を推論と区別（B16）、Gemlings の fork（C0a）とコア開発者の発言（C0b）、Box と ShadowRealm・SES の比較（C3）、上流化候補から Box を外す一文（C6）、推論の明示（D2）、冪等性キーの出典の格（D3）である。根拠 C4（Box を衛生の層として組み込む）と C5（Box 特有の攻撃を赤チームに入れる）は、Box を初期設計から外したため却下した。C5 が求めた PoC 自体は今回実行し、結果を本文に反映した。設計側では、作業台のプラグイン化（A5）、閾値の事前登録と独立したドリフト作成（D2）、燃料・RPC 頻度・journal 容量・応答サイズの上限（E5）、メタデータを制御平面で計算（E6）、ガードのないキャッシュを H2 の比較対象に追加（F4）、ベンダーの code mode を参照点に追加（F5）、Fiber ハンドラ・TracePoint/Prism の経験収集・段階4〜6 の一部・NOOA を初期計画から外す（G1）、入れ子の LLM 呼び出しをブローカーの副作用とする（G3）を反映した。設計 E1 が根拠に挙げた「taint 機構は 3.2 で削除」は、ノートに裏付けがないので本文に使わなかった。
