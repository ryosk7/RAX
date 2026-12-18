# Anthropic Messages stream fixtures

Written by hand from the documented streaming format (platform.claude.com, "Streaming messages", "Handle streaming
refusals", "Claude API errors"; API version 2026-10-21), not recorded from the live API. Recording real responses
needs a spending-capped key and is part of core/S3; until then these fixtures are the contract the adapter is tested
against. Each `.sse` file is one HTTP response body; events are separated by a blank line.
