s/x := -x/x = -x/
s/if x > 100 {/if x >= 100 {/
s/case 0, 5:/case 0, 6:/
s/r = r \* 3/r = r * 4/
s/return u8(a) < u8(b) || u8(b) >= 200 \&\& a != b/return u8(a) <= u8(b) || u8(b) > 200 \&\& a != b/
s/Neg  = 7,/Neg  = 201,/
s/r := r + 1/r = r + 1/
s/if !a \&\& (b || c) {/if !a \&\& b || c {/
s/case -128:/case -127:/
s/return b != 0 \&\& a \/ b > 1/return b != 0 \&\& a % b > 1/
s/r += 10$/r -= 10/
