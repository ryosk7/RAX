# A UserPromptSubmit hook: when the session's context has grown to LIMIT tokens or more, Ruby tells the model to do the
# turn's work in a subagent and keep only its report (docs/design/ruby-behind.md 29). The context is read from the
# transcript: the last model call's input, cache write and cache read. Below the limit it adds nothing.
#   settings: {"hooks": {"UserPromptSubmit": [{"hooks": [{"type": "command", "command": "ruby experiments/handoff/hook.rb"}]}]}}
require "json"

module Handoff
  LIMIT = Integer(ENV.fetch("RAX_HANDOFF_LIMIT", "100000"))
  TEXT = "This session's context is %<k>dk tokens, so every step you take here reads all of it again. Do this " \
         "turn's work in one subagent (the Agent tool, general-purpose): brief it with what it needs from this " \
         "conversation, and finish from what it reports back."
  # RAX_HANDOFF_MODEL (e.g. haiku): ask for the subagent on that model, which the Agent tool's `model` takes.
  MODEL = ENV["RAX_HANDOFF_MODEL"].to_s[/\A[a-z]+\z/]

  module_function

  def text(n)
    t = format(TEXT, k: n / 1000)
    MODEL ? t.sub("(the Agent tool, general-purpose)", "(the Agent tool, general-purpose, with model: \"#{MODEL}\")") : t
  end

  def context(transcript)
    last = nil
    File.foreach(transcript) do |l|
      next unless l.include?("\"usage\"")

      u = (JSON.parse(l) rescue next).dig("message", "usage") or next
      last = u
    end
    last ? last["input_tokens"].to_i + last["cache_creation_input_tokens"].to_i + last["cache_read_input_tokens"].to_i : 0
  end

  def main(io)
    inp = JSON.parse(io.read)
    path = inp["transcript_path"].to_s
    n = File.file?(path) ? context(path) : 0
    return if n < LIMIT

    puts JSON.generate(hookSpecificOutput: { hookEventName: "UserPromptSubmit", additionalContext: text(n) })
  end
end

Handoff.main($stdin) if $PROGRAM_NAME == __FILE__
