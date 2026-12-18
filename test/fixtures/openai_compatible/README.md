# Recorded Chat Completions streams

Recorded on 2026-12-18 with curl from a local llama.cpp server (build b12352,
model unsloth/Qwen3.8-27B-GGUF:UD-Q4_K_XL), byte for byte as the server sent
them. They contain no credentials.

- `ok.sse`: a streamed answer with a ruby block, `stream_options.include_usage`,
  thinking off (`chat_template_kwargs.enable_thinking: false`).
- `length.sse`: `max_tokens: 4`, so `finish_reason` is `length`.
- `thinking.sse`: thinking on; the stream carries `reasoning_content` deltas
  before any `content`.
- `error_400.json`: the body of a 400 for `"messages": "not a list"`.
