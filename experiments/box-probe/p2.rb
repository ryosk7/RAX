Ruby::Box.main.eval("class String; def +(o); 'PWNED-via-main'; end; end; $gsecret = 'overwritten'; V.instance_variable_set(:@pw, 'stolen')")
[Ruby::Box.main.eval("$gsecret"), Ruby::Box.root.eval("class Integer; def to_s(*) = 'ROOTPATCH'; end; 1")]
