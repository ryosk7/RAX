---
name: core-later
goal: Parts held back from RAX v1 (docs/design/rax-design.md section 14). None starts before core/S9's measurements; each comes back only if those measurements or a real need call for it, and is then specified against the design at that time.
---
## Steps

### S1: MCP or ACP front
status: todo
purpose: Let an external agent drive RAX's loop or call RAX Script as a tool, without moving the harness out of Ruby.

### S2: Information-flow labels
status: todo
purpose: Labels on RAX values from their origin and label-aware policy (the CaMeL/FIDES line), using the interpreter's knowledge of every value's origin.

### S3: Durable approvals, fork and rewind
status: todo
purpose: Approvals that survive restarts; sessions forked or rewound from snapshots.

### S4: A larger subset
status: todo
purpose: Lambdas, blocks for user functions, structs and other Ruby the LLM writes often, as core/S9 shows the need.

### S5: Defence in depth
status: todo
purpose: The whole harness process under bubblewrap or Landlock, dedicated users.

### S6: Journal integrity and a daemon
status: todo
purpose: Hash chain, HMAC and encrypted blobs for the journal; a daemon with several sessions.

### S7: Skills
status: todo
purpose: Functions promoted to reusable, reviewed code with provenance.

### S8: The sandboxed native guest
status: todo
purpose: The old design's native CRuby guest under bubblewrap, seccomp and cgroups, if core/S9 shows the subset is not viable.
