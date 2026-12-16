# 書式より先にコンテキスト構造を削れ

結論から書く。AI Agent Harness でトークンを最も大きく削れるのは、Markdown を別の書式に置き換えることではない。効くのは**コンテキストの構造設計**である。具体的には、prefix を固定してキャッシュを効かせる配置、ツール定義の遅延ロード、コード実行による中間結果の隔離、参照（パス・URL・ID）だけを常駐させる設計の4つで、ベンダーの自己申告値は数十%から99%台の削減を示す。書式側で根拠が比較的固いのは3点に限られる。指示の境界を XML タグで区切ること、JSON のツール結果を minify すること、一様な配列だけを表形式にすることだ。TOON のような新しい圧縮記法は、入力の削減効果は確認されている。しかし独立評価では、精度が同等か低下し、モデルに書かせると壊れる。書式の効果はモデルが強いほど小さくなる。一方、フロンティアモデル（Claude 4.x〜5.x、GPT-5 full、Gemini Pro 級）を対象にした独立の書式比較は、今回の調査では一件も見つからなかった。したがって優先すべき順序は「キャッシュ配置 → ツール定義の削減と遅延ロード → 機械的強制によるプロンプト規則の削除 → データの minify と形状別の書式 → 指示の英語化」である。新記法は自分のモデルで測ってから採用するべきだ。本レポートでは、各数値の出所を**【ベンダー自己申告】**（提供元自身の内部評価や自社製品の主張）、**【独立】**（第三者のブログ、ベンチマーク、プレプリント）、**【独立・査読】**（査読付き会議・論文誌）で区別する。

## 構造の工夫は数十〜99%を削り、書式の工夫は一桁から数十%を削る

議論の前提として、エージェントループではコストの大半が入力側にある。Manus の報告では、入力と出力の比が約 100:1、典型的なタスクで約50回のツール呼び出しが発生する。Claude Sonnet のキャッシュ済み入力と未キャッシュ入力の価格差は $0.30 対 $3/MTok で、10倍ある。Manus はこれを根拠に、KV キャッシュのヒット率を「最も重要な単一の指標」と呼んでいる【ベンダー自己申告、ただし価格比であり実測の節約額ではない】([Manus](https://manus.im/blog/Context-Engineering-for-AI-Agents-Lessons-from-Building-Manus))。Anthropic のキャッシュ読み出しは入力単価の **0.1×** で、Opus 5.5 / Sonnet 5.5 では **0.05×** である。prefix は `tools` → `system` → `messages` の順に構築され、**ツール定義を変えると全体が無効化される**([Claude docs](https://platform.claude.com/docs/en/build-with-claude/prompt-caching))。OpenAI と Gemini も完全一致する prefix をキャッシュし、静的な内容を先頭に、可変の内容を末尾に置くよう求めている([OpenAI](https://developers.openai.com/api/docs/guides/prompt-caching)、[Google](https://aistudio.google.com/docs/caching))。ここから設計上の制約が導ける。prefix を書き換える手法、つまりツール一覧を動的に増減する、履歴を書き換える、システムプロンプト先頭にタイムスタンプを入れる、といった手法は、それで削れる量がキャッシュ喪失による損失を上回らない限り損になる。

この制約の下で大きく効く構造上の手法は3系統ある。1つ目は**ツール定義の遅延ロード**である。Anthropic の実測では、GitHub MCP は35ツールで約26K トークン、5サーバ58ツールの合計で約55K トークンを消費した。最適化前には134K に達した例もある。`defer_loading` を使う Tool Search では、50以上のツールを抱えた状態で初期コンテキストが約77K から約8.7K に減った（**85%削減**）。同時に、ツール選択精度は Opus 4 で 49%→74%、Opus 4.5 で 79.5%→88.1% に上がったと報告されている【ベンダー自己申告】([Anthropic](https://www.anthropic.com/engineering/advanced-tool-use))。遅延ロードしたツールは検索後に末尾へ追記されるので、キャッシュは壊れない。ただし、ツールが10未満の場合や毎回すべてを使う場合は不要だとされている。2つ目は**コード実行をツールインターフェースにする**手法である。Programmatic Tool Calling は、複雑な調査タスクで平均トークンを 43,588→27,297（**−37%**）に減らし、精度も小幅に上げたと報告されている【ベンダー自己申告】([Anthropic](https://www.anthropic.com/engineering/advanced-tool-use))。Cloudflare の Code Mode MCP は、2,500超のエンドポイントを `search()` と `execute()` の2ツール、約1,000トークンで扱う。ネイティブ MCP で全スキーマを読み込むと約117万トークンかかるという【ベンダー自己申告】([Cloudflare](https://blog.cloudflare.com/code-mode-mcp/))。「150,000→2,000 トークン」という Anthropic の数値は、ベンチマークではなく単一の例示である([Anthropic](https://www.anthropic.com/engineering/code-execution-with-mcp))。学術側では CodeAct が、JSON やテキストによる行動表現に比べて「最大20%高い成功率」を示した【独立・査読、ICML 2024】([arXiv 2402.01030](https://arxiv.org/abs/2402.01030))。ただし、トークン削減幅を独立に追試した例は見つからなかった。代償として安全なサンドボックスが必要になる。3つ目は**参照を常駐させ、本文は必要時に取りに行く**設計である。Agent Skills は name と description だけを常駐させ、SKILL.md と付属ファイルは関連すると判断されたときに読む3段階のロードを採る([Anthropic](https://www.anthropic.com/engineering/equipping-agents-for-the-real-world-with-agent-skills))。Manus は、URL やパスが残る場合に限って本文を捨てる「復元可能な圧縮」を勧めている。なお Skills の記事には**トークン数も精度も一切示されていない**。この設計の効果は、構造的に妥当というだけで、まだ定量化されていない。

コンテキストを削ることは、コストだけでなく品質にも効く。Chroma が18モデルで行った調査では、単純なタスクでも入力長によって性能が大きく変動した。LongMemEval では、約300トークンに絞ったプロンプトが約113K トークンの全量プロンプトを一貫して上回った【独立、ただし Chroma は検索系ベンダー】([Chroma](https://www.trychroma.com/research/context-rot))。Anthropic の context editing は、100ターンの評価でトークンを **−84%**、性能を +29% と報告している。memory tool と併用すると +39% だという【ベンダー自己申告、ベースラインと手法は非開示】([Claude blog](https://claude.com/blog/context-management))。サブエージェントについては、Anthropic のマルチエージェント構成が単体の Opus 4 を内部評価で90.2%上回った。その一方で、チャットの約15倍のトークンを消費した([Anthropic](https://www.anthropic.com/engineering/multi-agent-research-system))。つまりサブエージェントはリードエージェントの文脈を守る手段であり、総コストを下げる手段ではない。

## 指示は XML タグで区切り、規則は機械へ移し、言語は英語で書く

「Markdown を超える表現力」を指示側で最も安く得る方法は、XML タグを**区切り記号として**使うことである。Anthropic は、指示、文脈、例、可変入力が混在するプロンプトでは `<instructions>`・`<context>`・`<document index="n">` のようなタグで種類ごとに包むと、Claude が曖昧さなく解釈できると述べている。20K トークンを超える入力では、長い文書を先頭に、問いを末尾に置くと「最大30%」応答品質が上がるとする【ベンダー推奨、比較ベンチマークは非公開】([Anthropic](https://platform.claude.com/docs/en/build-with-claude/prompt-engineering/claude-prompting-best-practices))。OpenAI の GPT-4.1 ガイドは Markdown 見出しから始めることを推奨し、XML も同等に良いとしている。JSON については、冗長でエスケープのオーバーヘッドがあり、長文脈テストで「特に悪かった」と書いている【ベンダー推奨】([OpenAI](https://developers.openai.com/cookbook/examples/gpt4-1_prompting_guide))。独立研究の He et al. は、同じ内容でも書式によって GPT-3.5 の HumanEval が 40.2〜59.8 の幅で振れることを示した。一方で GPT-4 は頑健で、最適な書式はモデルファミリー間でほとんど移転しなかった【独立】([arXiv 2411.10541](https://arxiv.org/html/2411.10541v1))。ここから言える実務上の結論は2つある。タグや見出しはどちらも安いので、境界を明確にする目的で使えばよい。ただし「どの書式が最適か」はモデルごとの回帰テストで決めるしかない。付随する知見として、プロンプトから Markdown を減らすと出力の Markdown も減る、という Anthropic の指摘がある。指示の書式は出力の書式も誘導するということだ。

手順や仕様を書く場合、擬似コードには査読付きの裏付けがある。Mishra et al. は132タスクで、擬似コード形式の指示が自然言語の指示に比べて分類で F1 を絶対値 7〜16 ポイント、生成で ROUGE-L を相対 12〜38% 改善したと報告した【独立・査読、EMNLP 2023】([arXiv 2305.11790](https://arxiv.org/pdf/2305.11790))。ただし対象は CodeGen と BLOOM という旧世代のオープンモデルで、2025〜2026年のフロンティアモデルでの追試はない。Mermaid、DOT、PlantUML、状態機械 DSL を指示の入力として使った場合の遵守率を測った研究は、今回の調査では見つからなかった。既存のベンチマークは図の**生成**を測るもので、そこでは構文エラーが目立つ([arXiv 2511.14967](https://arxiv.org/pdf/2511.14967)、[arXiv 2407.05183](https://arxiv.org/pdf/2407.05183))。

指示のトークンを最も確実に減らす方法は、指示を書かないことである。OpenAI の Structured Outputs は、スキーマを文脈自由文法に変換して不正なトークンをマスクする。これにより、複雑な JSON スキーマ評価で、旧モデルの40%未満に対して **100%** の遵守を達成した【ベンダー自己申告】([OpenAI](https://openai.com/index/introducing-structured-outputs-in-the-api/))。Anthropic も、前置きを抑えたいなら structured outputs かツール呼び出しを使い、漏れた分は後処理で落とすよう勧めている。書式規則、命名規則、前提条件をスキーマ、リンター、フックに移せば、その分のプロンプトを削除できる。しかも遵守は確率的なものから保証されたものに変わる。注意点として、Tam et al. は出力を厳格な JSON に強制すると推論が劣化すると示した。Claude 3 Haiku の GSM8K は、テキスト出力で 86.5 だったのが JSON モードで 23.4 に落ちた【独立・査読、EMNLP 2024 Industry、小型・旧モデルのみ】([arXiv 2408.02442](https://arxiv.org/html/2408.02442v3))。したがって制約は最終出力にだけかけ、推論過程には課さないのが原則である。なお、フックやリンターへの移行で削れるトークン量を測定した研究は見つからなかった。

日本語圏の harness に特有のレバーもある。ある顧客対応プロンプトの計測では、英語原文と日本語訳のトークン数が Claude Opus/Sonnet 5.5 で 47 対 71、Claude Haiku 4.5 で 35 対 71 だった【独立、ただしプロンプト1本のみ】([HF dataset](https://huggingface.co/datasets/JOHNISKING/token-cost-by-language-claude-gemini))。精度面では、P-MMEval が英語プロンプトと母語プロンプトの差を「2%以内」とした。例外は翻訳タスクである([arXiv 2411.09116](https://arxiv.org/pdf/2411.09116))。別の研究では、母語プロンプトのほうがわずかに良かった([arXiv 2512.02841](https://arxiv.org/pdf/2512.02841))。システムプロンプトを英語で書き、「日本語で応答せよ」と明示する構成は、トークン面で有利で、精度の損失は小さいと推定できる。ただし、英語のシステムプロンプトで日本語を出力させる条件を現行の Claude や GPT で直接測った研究はない。また、利用者にそのまま見せる日本語の定型文は、日本語のまま残すべきだ。LLMLingua 系の圧縮は「最大20倍」と謳っている。しかし圧縮後のテキストは "reanged" のように崩れる([microsoft/LLMLingua](https://github.com/microsoft/LLMLingua))。「not」が一語落ちるだけで意味が反転する指示には使わず、検索結果やログなどデータ側に限定するべきである。

## ツール定義はネイティブの `tools` に置いたまま中身を痩せさせる

TypeScript、Python の型ヒント、GraphQL SDL は、同じスキーマを JSON Schema より大幅に短く書ける。schema-token-bench では、Claude トークナイザ上で pretty-print した JSON Schema を1としたとき、GraphQL が 0.40×、Python 型ヒントが 0.43×、TypeScript が 0.44×、minify した JSON Schema が 0.69× だった。description を外すと TypeScript は 0.29× まで下がる【独立ブログ、トークン数のみで**精度は未検証**】([schema-token-bench](https://github.com/fotoetienne/schema-token-bench))。OpenAI のオープンウェイトモデル gpt-oss は、実際にツールを TypeScript 風の `namespace functions { … }` として描画している([OpenAI Harmony](https://developers.openai.com/cookbook/articles/openai-harmony))。とはいえ、独自の TypeScript 記法をシステムプロンプトに埋め込むのは勧めにくい。OpenAI は、API の `tools` フィールド経由で渡したほうがシステムプロンプトへの注入より SWE-bench Verified の通過率が **2% 高かった**と報告し、`tools` フィールドだけを使うよう推奨している【ベンダー自己申告】([OpenAI](https://developers.openai.com/cookbook/examples/gpt4-1_prompting_guide))。TypeScript 記法と JSON Schema で呼び出し精度を比べた対照実験は、フロンティアモデルでは見つからなかった。さらに Anthropic がツールスキーマを内部でどう描画しているかは公開されていない。

したがって根拠のある手順は、ネイティブの `tools` を使い続け、そこに入る中身を削ることになる。具体的には、description を短くする、同時にロードするツールを減らす、重複や曖昧さのあるツールを統合する、散文でスキーマを繰り返さない、の4点である。Anthropic は、重複して選択が曖昧になるツール群を典型的な失敗パターンとして挙げ、最小限で成り立つツールセットを勧めている([Anthropic](https://www.anthropic.com/engineering/effective-context-engineering-for-ai-agents))。逆方向の投資もある。ツールごとに1〜5個の使用例を添えると、複雑なパラメータの精度が 72%→90% に上がったという【ベンダー自己申告】([Anthropic](https://www.anthropic.com/engineering/advanced-tool-use))。トークンを払って精度を買う選択肢であり、遅延ロードと組み合わせれば常駐コストに響かない。動的なツール選択のやり方は2つに分かれる。Manus は、途中でツールを増減するとキャッシュが壊れモデルも混乱するとして、全ツールを定義したままロジットをマスクする方式を採った。`browser_` のような名前接頭辞でツール群を制御している([Manus](https://manus.im/blog/Context-Engineering-for-AI-Agents-Lessons-from-Building-Manus))。Tool Search の追記方式と Manus のマスク方式は、どちらも prefix を変えないという点で一致している。

## データは minify を基本とし、表形式は一様な配列の読み取りだけに使う

ツール結果の書式で、リスクなしに得られる最大の節約は **JSON の minify** である。TOON の README 自身の計測でも、pretty JSON が 4,308 トークンに対し compact JSON は 2,892 トークンだった([toon-format/toon](https://github.com/toon-format/toon))。モデルに新しい構文を覚えさせる必要もない。Manus はキャッシュのために、キー順を固定した決定的なシリアライズを勧めている。

TOON のような記法の評価は、データの形状と方向で分けて考える必要がある。TOON の自己申告ベンチマークでは、精度 72.2% ±2.8、2,474 トークンで、比較対象（compact JSON 69.0%/2,892、pretty JSON 71.4%/4,308）より効率が良かった。ただし README 自身が、信頼区間が重なっていて有意差はないと書いている【ベンダー自己申告】。節約幅も比較対象で大きく変わる。フラットなデータでは compact JSON 比 −35.2% だが、構造の混在したデータでは compact JSON 比 **+1.6%**、半一様なイベントログでは **+19.9%** と、かえって増えている。純粋な表データでは CSV より +5.9% 大きい([toon-format/toon](https://github.com/toon-format/toon))。独立評価はより厳しい。GPT-4.1-nano で1,000件の表を引かせたテストでは、TOON は 47.5% で12形式中9位だった。JSON は 52.3%、Markdown-KV は **60.7%** で首位、CSV は 44.3% だった【独立】([improvingagents](https://www.improvingagents.com/blog/is-toon-good-for-table-data))。出力形式として TOON を使うと、深い階層のデータで one-shot 正答率が **0.0%**、請求書データではトークンが JSON の約2倍に増えた【独立、プレプリント】([arXiv 2603.03306](https://arxiv.org/html/2603.03306))。マルチターンのツール呼び出しで TOON を評価した Kutschka & Geiger は、入力側だけ TOON にすると総トークンが −2〜−18% 減る一方、精度が下がることを示した。ツール呼び出し自体も TOON で出させると、全構成で4ポイント以上精度が下がり、パース失敗による追加ターンで総トークンが JSON より増えた。結論は TOON は「既定値としては安全でない」というものだった【独立、プレプリント、オープンウェイト5構成のみ。要旨の「9pp」と図の「11〜99pp」が食い違う内部不整合あり】([arXiv 2605.29676](https://arxiv.org/html/2605.29676))。

形状別に整理するとこうなる。幅の広い表や深くネストしたデータでは、値の近くにラベルがある書式が小型モデルで強い。ネストした設定データでは、GPT-5 Nano で YAML が 62.1%、JSON が 50.3%、XML が 44.4% だった。XML はトークンも最大だった【独立】([improvingagents](https://www.improvingagents.com/blog/best-nested-data-format))。ただし YAML が安いのは pretty JSON と比べた場合で、minify した JSON よりは約19%大きい([nathom](https://nathom.github.io/llm-data-formats))。モデルが強くなると書式の効果は薄れる。TOON のベンチマークでも grok-4.5 は全形式で 94.5〜97.1% に収まった。11モデルの SQL 生成実験では、書式は全体精度に有意な影響を与えなかった（p=0.484）【独立】([arXiv 2602.05447](https://arxiv.org/abs/2602.05447))。ここから導ける運用は次のとおりである。既定は minify した JSON とする。大量で一様な配列をモデルが**読むだけ**の場合に限り、CSV、Markdown 表、TOON といった表形式を検討する。モデルに**書かせる**引数は JSON のままにする。冗長な検索結果やログは、元へのパスを残したうえで要約、切り詰め、圧縮をかける。注意すべきは、上記の数値がすべて o200k_base や cl100k_base で計測されていることだ。**Claude のトークナイザでこれらの形式を比較した公開計測は見つからなかった**。

## Harness 構築者への優先順位付き推奨

上の根拠を、効果の大きさ、根拠の強さ、導入リスクで並べると次の順になる。

| 優先 | 施策 | 主な根拠 | 根拠の種別 | 注意点 |
|---|---|---|---|---|
| 1 | prefix を tools → system → 安定文書 → 追記専用の履歴の順に固定し、キャッシュのブレークポイントを置く。タイムスタンプを先頭に置かない。シリアライズは決定的にする | 読み出し 0.1×（Opus/Sonnet 5.5 は 0.05×）、ツール変更で全体が無効化([Claude docs](https://platform.claude.com/docs/en/build-with-claude/prompt-caching)) | 価格仕様と実務報告 | 以下のすべての施策がこの制約に従う |
| 2 | ツールが10以上、または定義が約10K トークン超なら遅延ロード（Tool Search 型）にする。ツール群を最小化・統合する | 85%削減、選択精度向上([Anthropic](https://www.anthropic.com/engineering/advanced-tool-use)) | ベンダー自己申告 | 検索1回ぶんのレイテンシが加わる |
| 3 | 多段のツール呼び出しや大量データの加工はコード実行に回し、フィルタ済みの結果だけを返す | −37%で精度も小幅向上([Anthropic](https://www.anthropic.com/engineering/advanced-tool-use))、CodeAct で最大+20%成功率([arXiv](https://arxiv.org/abs/2402.01030)) | 自己申告＋査読 | サンドボックスと監視が必須。単発の呼び出しには不要 |
| 4 | 書式、命名、前提条件の規則を structured outputs、スキーマ、リンター、フックへ移し、プロンプトから削除する | 遵守 40%未満→100%([OpenAI](https://openai.com/index/introducing-structured-outputs-in-the-api/)) | ベンダー自己申告 | 制約は最終出力のみ。推論には課さない([arXiv 2408.02442](https://arxiv.org/html/2408.02442v3)) |
| 5 | 参照（パス、URL、ID）を常駐させ、本文は必要時に取得する。Skills 型の3段階ロードを使う。捨てるのはパスが残る本文だけにする | Claude Code / Manus の設計([Anthropic](https://www.anthropic.com/engineering/effective-context-engineering-for-ai-agents)、[Manus](https://manus.im/blog/Context-Engineering-for-AI-Agents-Lessons-from-Building-Manus)) | 設計原則（定量値なし） | description の質がルーティング精度を決める |
| 6 | 古いツール結果の消去や圧縮は、上限付近でまとめて行う | −84%トークン([Claude blog](https://claude.com/blog/context-management))、長文脈で劣化([Chroma](https://www.trychroma.com/research/context-rot)) | 自己申告＋独立 | 実行のたびにキャッシュが壊れるので頻度を下げる |
| 7 | ツール結果の JSON を minify する。一様な大配列で読むだけのものに限り表形式にする。モデルに書かせる部分は JSON のまま | pretty 4,308 対 compact 2,892([toon-format](https://github.com/toon-format/toon))、TOON 出力の破綻([arXiv 2605.29676](https://arxiv.org/html/2605.29676)) | 独立＋自己申告 | 小型モデルではラベル付き形式（Markdown-KV、YAML）が精度で有利 |
| 8 | 指示は XML タグで種類ごとに区切り、長文書は先頭、問いは末尾に置く。手順は擬似コードや番号付きの段階で書く。強調語（CRITICAL 等）を削る | [Anthropic](https://platform.claude.com/docs/en/build-with-claude/prompt-engineering/claude-prompting-best-practices)、[arXiv 2305.11790](https://arxiv.org/pdf/2305.11790) | ベンダー推奨＋査読（旧モデル） | 最適な書式はモデルファミリー間で移転しない |
| 9 | システムプロンプトを英語化し、日本語での応答を明示的に指示する | 47 対 71 トークン([HF](https://huggingface.co/datasets/JOHNISKING/token-cost-by-language-claude-gemini))、精度差は2%以内([arXiv 2411.09116](https://arxiv.org/pdf/2411.09116)) | 独立（サンプル極小） | 日本語の定型文や文化依存のタスクは例外 |
| 10 | ツールの使用例は遅延ロードと組み合わせて足す | 72%→90%([Anthropic](https://www.anthropic.com/engineering/advanced-tool-use)) | ベンダー自己申告 | トークンを払って精度を買う施策 |

逆に、採用を保留すべきものもある。TOON や TRON をツール呼び出しの出力形式として既定にすること、独自の TypeScript 記法をシステムプロンプトへ注入してネイティブの `tools` を置き換えること、LLMLingua 系の圧縮を指示やスキーマにかけること、Mermaid や DSL を検証なしに仕様の正本とすることがそれに当たる。

### 自分で測る価値のある空白

公開エビデンスでは決着していない点が多い。以下は harness 構築者が自前の評価で埋める価値が高い。

- **Claude トークナイザ上の形式比較**。JSON（pretty / minify）、YAML、CSV、Markdown 表、TOON について、自分の実データの tool result を Anthropic のトークン数計測 API で数える。公開計測は o200k や cl100k ばかりである。
- **フロンティアモデルでの書式と精度の関係**。自分が使う Claude、GPT、Gemini で、ラベル付き形式と位置依存形式の lookup 精度を比べる。独立研究は小型・旧モデルに偏っている。
- **ツール定義の記法と呼び出し精度**。TypeScript 風と JSON Schema、description の長さを変えて比べる。トークン差は測られているが、精度の対照実験は存在しない。
- **英語システムプロンプト＋日本語出力**。現行モデルで指示遵守と日本語出力の品質を測る。日本語に特化した研究はなく、トークン比の根拠もプロンプト1本しかない。
- **Skills 型の段階ロードと単一プロンプトの比較**。常駐トークン、ルーティングの誤り率、タスク成功率を比べる。Anthropic 自身も数値を出していない。
- **キャッシュヒット率と、文脈消去・要約の頻度のトレードオフ**。エンドツーエンドの節約額を測った公開研究はない。
- **規則をフックやリンターへ移した前後の比較**。プロンプトのトークン数と違反率を測る。定量化した研究はない。
- **Mermaid、状態機械 DSL、擬似コードによる仕様の遵守率**を、散文の仕様と比べる。理解側の研究が見当たらない。
- **ベンダー自己申告値の追試**。85%、37%、84%、99.9% といった数値は、いずれも内部評価か、素朴なベースラインとの比較である。

## Conclusion

この調査で見方が変わった点は、「表現力と低トークンの両立」は書式選びの問題ではなく、何を常駐させ、何を外に出すかの問題だということである。表現力の高い構造、つまりスキーマ、手順、大量のデータは、文脈に書き込むよりも、ツール、コード、ファイル、検証器の側に置くほうが安く、しかも強い。文脈には境界を示すタグ、短い参照、判断に必要な理由だけを残せばよい。新しい記法が謳う削減は、比較対象を pretty JSON にした場合の数字であることが多い。compact JSON を比較対象にし、エージェントのループ全体で測ると、削減は小さくなるか、マイナスに転じる。

もう一点は、エビデンスの非対称性である。大きな削減幅を示す数字はベンダーの自己申告に集中している。独立研究は、書式の効果が小さいこと、または新記法が壊れることを示すものが多い。そして、どちらも現行のフロンティアモデルを直接は測っていない。したがって harness 構築者にとって最も価値のある投資は、特定の記法を採用することではない。自分のモデル、自分のデータ、自分のタスクで、トークン数・キャッシュヒット率・タスク成功率を同時に記録する評価基盤を先に作ることである。上の推奨順位は、その基盤で検証する仮説の優先順位として使ってほしい。
