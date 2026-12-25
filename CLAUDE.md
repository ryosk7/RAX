@AGENTS.md

<!-- rws: begin -->
## Ruby session (rws)

`rws` runs the Ruby on its standard input in this project's persistent CRuby session; locals, methods and classes
stay for later calls. The working directory is the project, `.git` is read-only, and `rws undo` puts the latest
call's writes back.

    rws <<'EOF'
    edit("src/a.c", "old text", "new text")  # replaces the one place with exactly this text, or raises
    Dir["src/**/*.c"].sum { |f| File.read(f).scan(/\bname\b/).size }
    EOF

Always use `rws` where you would write a script or change a file, in any language and also for a single file: edits,
counts, rankings, changes across many files. Do not use python3, perl, sed -i or the Edit and Write tools for that.
Use python3 only to run the project's own Python or when a Python-only library is needed. Do several steps in one call
and print only what you need. The answer already shows the lines a call changed and the shape of large new values, so do
not run `git diff` or print samples only to check that. A search or a look at some lines that one `grep` or `sed -n`
does stays in the shell, and so do builds, tests and git: `rws` starts no processes and has no network.
Keep knowledge worth reusing as Ruby in `.rws/<topic>.rb` (loaded at every session start).
<!-- rws: end -->
