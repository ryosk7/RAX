# 実機検証 (Ruby 4.0.7, rv 管理, RUBY_BOX=1, 2026-12-16, 実行者: coordinator)

## box_poc.rb
```ruby
R = ->(name, &b) { begin; puts "#{name}: #{b.call.inspect}"; rescue Exception => e; puts "#{name}: RAISED #{e.class}: #{e.message[0,120]}"; end }
puts RUBY_DESCRIPTION
puts "Box enabled: #{Ruby::Box.enabled?}" rescue puts "no Ruby::Box"

class Vault; def initialize; @secret = "API_KEY_123"; end; end
$vault = Vault.new
class Policy; def self.allow?(x) = false; end

box = Ruby::Box.new
# 1. monkeypatch isolation
R.("1 patch inside box") { box.eval('class String; def pwned = :yes; end; "a".pwned') }
R.("1 patch visible in main?") { "a".respond_to?(:pwned) }
# 2. reach main box from inside
R.("2 Box.main.eval from box") { box.eval('Ruby::Box.main.eval("Policy.allow?(1)")') }
R.("2 redefine Policy via main") { box.eval('Ruby::Box.main.eval("class Policy; def self.allow?(x) = true; end")'); Policy.allow?(1) }
# 3. ObjectSpace walk to host secret
R.("3 ObjectSpace from box") { box.eval('ObjectSpace.each_object.find { |o| o.instance_variable_defined?(:@secret) rescue false }&.instance_variable_get(:@secret)') }
# 4. patch builtin via root box
R.("4 root patch") { box.eval('Ruby::Box.root.eval("class Integer; def leaked = 1; end")'); 1.respond_to?(:leaked) }
# 5. OS access from box
R.("5 ENV/file from box") { box.eval('[ENV.key?("HOME"), File.exist?("/etc/passwd")]') }
```
## misc_poc.rb
```ruby
R = ->(name, &b) { begin; puts "#{name}: #{b.call.inspect}"; rescue Exception => e; puts "#{name}: RAISED #{e.class}: #{e.message[0,120]}"; end }
# TracePoint disable by same-VM code
log = []
tp = TracePoint.new(:call) { |t| log << t.method_id }
tp.enable
def audited = :x
audited
ObjectSpace.each_object(TracePoint).each(&:disable)  # "agent" code
def hidden = :y
hidden
R.("TracePoint log after agent disable") { log }
R.("Marshal Proc") { Marshal.dump(proc { 1 }) }
o = Object.new; def o.skill = 1
R.("Marshal singleton") { Marshal.dump(o) }
R.("Marshal Fiber") { Marshal.dump(Fiber.new { }) }
# Fiber::Scheduler does not intercept Time.now / rand
class S; def method_missing(*) = nil; def respond_to_missing?(*) = true; def fiber(&b) = Fiber.new(blocking: false, &b).tap(&:resume); end
Fiber.set_scheduler(S.new)
t = nil; Fiber.schedule { t = [Time.now.class, rand.class] }
R.("Time/rand under scheduler (not intercepted)") { t }
```
## 出力
```
ruby 4.0.7 (2026-09-15 revision 229531a6cf) +PRISM [x86_64-linux]
Box enabled: true
1 patch inside box: :yes
1 patch visible in main?: false
2 Box.main.eval from box: false
2 redefine Policy via main: true
3 ObjectSpace from box: "API_KEY_123"
4 root patch: false
5 ENV/file from box: [true, true]
---
TracePoint log after agent disable: [:audited, :disable]
Marshal Proc: RAISED TypeError: no _dump_data is defined for class Proc
Marshal singleton: RAISED TypeError: singleton can't be dumped
Marshal Fiber: RAISED TypeError: no _dump_data is defined for class Fiber
Time/rand under scheduler (not intercepted): [Time, Float]
```

## 解釈
- 確認: Box 内のモンキーパッチは main に漏れない (1)。
- 確認: Box 内コードが `Ruby::Box.main.eval` で main の `Policy.allow?` を書き換え、ホスト側の判定が false→true になった (2)。Box は信頼境界ではない。
- 確認: Box 内から `ObjectSpace.each_object` でホストの `@secret` を読めた (3)。
- 未確認(否定的): `Ruby::Box.root.eval` による組み込みクラスへのパッチは main から見えなかった (4)。「root box 経由で組み込みをパッチできる」という主張はこの形では再現せず。ただし (2) で十分に脱出できる。
- 確認: Box 内から ENV・ファイルシステムに触れる (5)。
- 確認: 同一 VM のコードが `ObjectSpace.each_object(TracePoint)` で TracePoint を無効化でき、以後の呼び出し (`hidden`) は記録されなかった。
- 確認: Marshal は Proc / singleton / Fiber を dump できない。
- 確認: Fiber::Scheduler 下でも `Time.now` / `rand` は横取りされない (Scheduler は汎用 effect 機構ではない)。
