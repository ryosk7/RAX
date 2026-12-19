# patch root box builtin, see from main
Ruby::Box.root.eval("class Array; def sum(*) = 4242; end")
Ruby::Box.main.eval("[1,2].sum")
