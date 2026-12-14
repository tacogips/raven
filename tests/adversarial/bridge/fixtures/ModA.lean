-- Module A of the two-module runtime test. `biasA` is a computed module-level
-- constant (0xA0000): the generated C keeps it in a global that only the
-- module initializer stores, so an export called without initialization reads 0.
-- `helper` has the same name as ModB's helper and different semantics.
@[noinline] def biasA : UInt32 := (List.replicate 3 (0x10 : UInt32)).foldl (· * ·) 0xA0

@[noinline] def helper (x : UInt32) : UInt32 := x + biasA

@[export raven_ma_tag]
def maTag (x : UInt32) : UInt32 := helper x

theorem maTag_spec (x : UInt32) : maTag x = x + 0xA0000 := rfl

-- Signed and Bool exports for the exhaustive ABI differential.
@[export raven_ma_div_i8]
def maDivI8 (a b : Int8) : Int8 := a / b

@[export raven_ma_lt_i16]
def maLtI16 (a b : Int16) : Bool := decide (a < b)

@[export raven_ma_neg_i64]
def maNegI64 (a : Int64) : Int64 := -a

@[export raven_ma_not]
def maNot (b : Bool) : Bool := !b
