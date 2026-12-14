-- raven-ir extract-lean (raven-ir/1 lean)
-- GENERATED from Odin source. Do not edit; regenerate with `raven-ir extract-lean`.
-- source: tests/ir_corpus/valid/scalars.odin
-- source-file: scalars.odin sha256=b2249f2261e06b25e80499bcebf27fafc764fdc0127164f76cb0aff2548a4387
-- overflow-default: wrap
-- body-sha256: 574a7abebc70bb4142c51d09b22238e2cbc2b3ef2d8bb92dfd9b2e047cad35bf
set_option linter.unusedVariables false
namespace Corpus

def raven_ofint_i64 (i : Int) : Int64 := Int64.ofInt i
def raven_ofint_u8 (i : Int) : UInt8 := UInt8.ofNat (i % 256).toNat
def raven_ofint_u32 (i : Int) : UInt32 := UInt32.ofNat (i % 4294967296).toNat

def U8_MAX : UInt8 := (255 : UInt8)
def I8_MIN : Int8 := (-128 : Int8)
def BIG : UInt64 := (18446744073709551615 : UInt64)
def LOW : Int64 := (-9223372036854775808 : Int64)

-- scalars.odin:10:1
def widen (a : UInt8) (b : Int8) (c : UInt16) (d : Int16) : Int64 := Id.run do
  return ((((raven_ofint_i64 (a.toNat : Int)) + (raven_ofint_i64 b.toInt)) + (raven_ofint_i64 (c.toNat : Int))) + (raven_ofint_i64 d.toInt))

-- scalars.odin:14:1
def narrow (x : UInt64) : UInt8 := Id.run do
  return (raven_ofint_u8 (x.toNat : Int))

-- scalars.odin:18:1
def reinterpret (x : Int32) : UInt32 := Id.run do
  return (raven_ofint_u32 x.toInt)

-- scalars.odin:22:1
def mix (a : UInt32) (b : Int32) : Int64 := Id.run do
  return ((raven_ofint_i64 (a.toNat : Int)) - (raven_ofint_i64 b.toInt))

-- scalars.odin:26:1
def limits (a : UInt8) (b : Int8) (c : UInt64) (d : Int64) : Bool := Id.run do
  return ((((decide (a = (255 : UInt8))) || (decide (b = (-128 : Int8)))) || (decide (c = (18446744073709551615 : UInt64)))) || (decide (d = (-9223372036854775808 : Int64))))

-- scalars.odin:30:1
def hex_literals (x : UInt32) : UInt32 := Id.run do
  return (((x &&& (4278255360 : UInt32)) ||| (10 : UInt32)) ||| (15 : UInt32))

end Corpus
