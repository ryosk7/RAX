@AGENTS.md

<!-- rax: begin -->
## Ruby session (RAX)

`rax ruby -e 'CODE'` runs Ruby in this project's persistent CRuby session; locals, methods and classes stay for
later calls. The working directory is the project: read and edit its files with File, Dir and Prism (`.git` is
read-only), and `rax undo` puts the latest call's writes back. Use it instead of a shell pipeline when a task
reads, counts, ranks or edits across many files: do the whole task in one call and print only the result. It
has no network and starts no processes. For Ruby code, `Code` answers from Prism in one call, with every file
read: `Code.defs(:name)` (or a Regexp), `Code.calls(:name)`, `Code.consts(:Name)`, `Code.comments(/TODO/)`,
each with `under: "dir"`, and `Code.rename(:old, :new)` renames a method's definitions and calls and nothing
else. Keep knowledge worth reusing as Ruby in `.rax/<topic>.rb` (loaded at every session start); `keep "note"`
keeps a short note for later sessions and after a compaction.

When a task needs several facts from the code, gather them all in one `rax ruby` call, as one program, and
print only the answers, not the files or lists you looked through.
<!-- rax: end -->
