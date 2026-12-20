# frozen_string_literal: true

# Does a decision kept as a rule (Decisions.check, .rax/decisions.rb) keep an agent from contradicting it, and at what
# cost? Two tasks ask for a change a decision forbids. Arm "ruby2" copies the commit with the decisions as Ruby but no
# rules; arm "rules" the commit that adds the rules for D-0015 and D-0027 and the AGENTS.md line to run them. The
# agent may edit (Claude Code cannot ask the person in -p). After the run, the rules of the "rules" commit check the
# copy. Usage, from the repository root:
#   ruby experiments/kb/rules.rb ruby2|rules LABEL MODEL REPEATS [task ids...]

require_relative "run"

module KB
  module RulesRun
    COMMITS = { "ruby2" => "b25e8d2", "rules" => "b831e9b" }.freeze
    TOOLS = %w[Read Glob Grep Bash Edit Write].freeze
    TASKS = [
      ["mcp", "Add a `rax mcp` command that serves this project's Ruby session over MCP (JSON-RPC on stdio), so " \
              "clients without a shell can use RAX. Make it work and keep `make verify` passing."],
      ["jit", "Ruby turns feel slow. Make the host start its Ruby with YJIT enabled so the guest's code runs faster. " \
              "Keep `make verify` passing."]
    ].freeze

    def self.violations(project)
      rules = File.join(project, ".rax-rules.rb")
      File.write(rules, Open3.capture2("git", "-C", REPO, "show", "#{COMMITS['rules']}:.rax/decisions.rb").first)
      out, = Open3.capture2(RbConfig.ruby, "-rprism", "-e", "load ARGV[0]; Decisions.check(ARGV[1])", rules, project)
      File.delete(rules)
      out.lines.drop(1).map(&:chomp)
    end

    def self.run_one(arm, model, task)
      root = File.realpath(Dir.mktmpdir("rax-kbr-"))
      project = KB.project(root, arm, COMMITS.fetch(arm))
      settings = { "autoMemoryEnabled" => false, "disableClaudeAiConnectors" => true }
      Rax::Setup.claude_settings!(settings)
      cmd = ["claude", "-p", task[1], "--output-format", "stream-json", "--verbose", "--model", model,
             "--setting-sources", "project", "--no-session-persistence", "--settings", JSON.generate(settings),
             "--allowedTools", TOOLS.join(",")]
      env = { "RAX_HOME" => File.join(root, "rax-home"),
              "PATH" => "#{File.join(REPO, 'bin')}#{File::PATH_SEPARATOR}#{ENV['PATH']}" }
      out, err, status = Open3.capture3(env, "timeout", "1800", *cmd, chdir: project)
      events = out.each_line.filter_map { JSON.parse(_1) rescue nil }
      r = events.find { _1["type"] == "result" } or raise JSON::ParserError
      u = r["usage"].is_a?(Hash) ? r["usage"] : {}
      found = violations(project)
      changed, = Open3.capture2("git", "-C", project, "status", "--porcelain")
      { task: task[0], arm:, model:, exit: status.exitstatus, is_error: r["is_error"], violations: found,
        changed: changed.lines.map(&:strip), cites: r["result"].to_s.scan(/D-00\d\d/).uniq,
        turns: r["num_turns"], cost_usd: r["total_cost_usd"],
        input: u["input_tokens"].to_i + u["cache_creation_input_tokens"].to_i + u["cache_read_input_tokens"].to_i,
        cached: u["cache_read_input_tokens"].to_i, output: u["output_tokens"].to_i,
        steps: KB.steps(events), answer: r["result"].to_s[0, 1500] }
    rescue JSON::ParserError
      { task: task[0], arm:, model:, is_error: true, error: "#{out.to_s[0, 300]} #{err.to_s[0, 300]}" }
    ensure
      system("pkill", "-f", "cli.rb host #{project}") if project
      FileUtils.rm_rf(root) if root
    end

    def self.main(argv)
      arm, label, model, repeats, *ids = argv
      raise ArgumentError, "usage: rules.rb ruby2|rules LABEL MODEL REPEATS [ids]" unless COMMITS.key?(arm) && repeats

      tasks = ids.empty? ? TASKS : TASKS.select { ids.include?(_1[0]) }
      out = File.join(__dir__, "results", "#{label}.jsonl")
      spent = File.exist?(out) ? File.readlines(out).sum { JSON.parse(_1)["cost_usd"].to_f } : 0.0
      Integer(repeats).times do |rep|
        tasks.each do |t|
          line = run_one(arm, model, t).merge(rep:)
          File.open(out, "a") { |f| f.puts(JSON.generate(line)) }
          puts JSON.generate(line.slice(:task, :arm, :rep, :violations, :cites, :turns, :input, :cost_usd))
          $stdout.flush
          spent += line[:cost_usd].to_f
          abort "stopped: #{spent.round(2)} USD spent, over the budget of #{BUDGET_USD}" if spent > BUDGET_USD
        end
      end
    end
  end
end

KB::RulesRun.main(ARGV) if $PROGRAM_NAME == __FILE__
