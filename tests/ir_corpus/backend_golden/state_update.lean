-- raven-ir extract-lean (raven-ir/1 lean)
-- GENERATED from Odin source. Do not edit; regenerate with `raven-ir extract-lean`.
-- source: tests/ir_corpus/valid/state_update.odin
-- source-file: state_update.odin sha256=a5ea6190852495c37e6d15d0845361c89923f3ac559095716d8862797a372dce
-- overflow-default: wrap
-- body-sha256: a420efcdaca8174aa3e6f2404b20d571dc2ed86e271d7c35dc4b8132d72fda4e
set_option linter.unusedVariables false
namespace Corpus

-- state_update.odin:7:1
inductive Dir where
  | Up
  | Down
  deriving Repr, DecidableEq, Inhabited
def Dir.value : Dir → Int
  | Dir.Up => 0
  | Dir.Down => 1

-- state_update.odin:12:1
structure Counter where
  n : UInt16
  hits : UInt16
  dir : Dir
  deriving Repr, DecidableEq, Inhabited

-- state_update.odin:18:1
def reset (s : Counter) : Counter := Id.run do
  let mut s := s
  s := ({ n := (0 : UInt16), hits := (0 : UInt16), dir := Dir.Up } : Counter)
  return s

-- state_update.odin:22:1
def flip (s : Counter) : Counter := Id.run do
  let mut s := s
  match s.dir with
  | Dir.Up =>
    s := { s with dir := Dir.Down }
  | Dir.Down =>
    s := { s with dir := Dir.Up }
  return s

-- state_update.odin:31:1
def bump (s : Counter) (u_by : UInt16) : (Counter × UInt16) := Id.run do
  let mut s := s
  if (decide (s.dir = Dir.Up)) then
    s := { s with n := (s.n + u_by) }
  else
    s := { s with n := (s.n - u_by) }
  s := { s with hits := (s.hits + (1 : UInt16)) }
  return (s, s.n)

-- state_update.odin:41:1
def double_bump (s : Counter) (u_by : UInt16) : (Counter × UInt16) := Id.run do
  let mut s := s
  let t1 := (_root_.Corpus.bump s u_by)
  s := t1.1
  let mut first : UInt16 := t1.2
  let mut second : UInt16 := (0 : UInt16)
  let t2 := (_root_.Corpus.bump s first)
  s := t2.1
  second := t2.2
  let t3 := (_root_.Corpus.flip s)
  s := t3
  return (s, second)

-- state_update.odin:49:1
def bump_and_report (s : Counter) : (Counter × UInt16) := Id.run do
  let mut s := s
  let t1 := (_root_.Corpus.bump s (1 : UInt16))
  s := t1.1
  let mut _ret : UInt16 := t1.2
  return (s, _ret)

-- state_update.odin:53:1
def snapshot_hits (s : Counter) : (Counter × UInt16) := Id.run do
  let mut s := s
  let mut before : Counter := s
  s := { s with hits := (0 : UInt16) }
  return (s, before.hits)

-- state_update.odin:59:1
def peek (s : Counter) : (Counter × UInt16) := Id.run do
  let mut s := s
  return (s, s.n)

end Corpus
