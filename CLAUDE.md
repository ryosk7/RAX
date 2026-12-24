@AGENTS.md

<!-- rws: begin -->
## Ruby session (rws)

`rws ruby -e 'CODE'` runs Ruby in this project's persistent CRuby session; locals, methods and classes stay for
later calls. The working directory is the project, `.git` is read-only, and `rws undo` puts the latest call's
writes back.

Always use `rws ruby` to work on the project's files, whatever language they are in and even for a single file:
listing, searching, reading, counting and editing. Do not use python3, sed, awk, grep, cat, or the Read, Grep,
Glob, Edit and Write tools for that. Do several steps in one call and print only what you need:

    rws ruby -e '
    Dir["src/**/*.c"].each { |f| File.foreach(f).with_index(1) { |l, i| puts "#{f}:#{i}: #{l}" if l.include?("name") } }
    s = File.read("src/a.c"); s.sub!("old text", "new text") or raise "not found"; File.write("src/a.c", s)
    '

The shell is for what `rws ruby` cannot do: it starts no processes and has no network, so run builds, tests and
git in the shell. Keep knowledge worth reusing as Ruby in `.rws/<topic>.rb` (loaded at every session start).
<!-- rws: end -->
