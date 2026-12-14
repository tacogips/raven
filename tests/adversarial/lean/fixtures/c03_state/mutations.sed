s/snap := s^/snap := Acc{v = s.v, n = s.n, last = s.last}/
s/s.hist.b = s.hist.a/s.hist.b = s.hist.b/
s/if first == 0 {/if first != 0 {/
s/if keep \&\& s.n > 0 {/if keep || s.n > 0 {/
s/return push(s, .Add, r)/return push(s, .Halt, r)/
s/s^ = Acc{last = .Halt, hist = Pair{b = 3}}/s^ = Acc{last = .Neg, hist = Pair{a = 3}}/
