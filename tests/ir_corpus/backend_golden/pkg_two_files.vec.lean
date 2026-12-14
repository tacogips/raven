-- raven-ir lean-vectors: expected values computed by the IR reference evaluator
-- seed 7, 12 vectors per procedure
import proofs.extracted.Corpus

-- start
#guard decide ((Corpus.start ({ phase := Corpus.Phase.Busy, left := (3 : UInt8) } : Corpus.Job) (0 : UInt8)) = ({ phase := Corpus.Phase.Busy, left := (3 : UInt8) } : Corpus.Job))
#guard decide ((Corpus.start ({ phase := Corpus.Phase.Idle, left := (127 : UInt8) } : Corpus.Job) (1 : UInt8)) = ({ phase := Corpus.Phase.Busy, left := (1 : UInt8) } : Corpus.Job))
#guard decide ((Corpus.start ({ phase := Corpus.Phase.Busy, left := (254 : UInt8) } : Corpus.Job) (2 : UInt8)) = ({ phase := Corpus.Phase.Busy, left := (254 : UInt8) } : Corpus.Job))
#guard decide ((Corpus.start ({ phase := Corpus.Phase.Done, left := (255 : UInt8) } : Corpus.Job) (3 : UInt8)) = ({ phase := Corpus.Phase.Done, left := (255 : UInt8) } : Corpus.Job))
#guard decide ((Corpus.start ({ phase := Corpus.Phase.Done, left := (100 : UInt8) } : Corpus.Job) (127 : UInt8)) = ({ phase := Corpus.Phase.Done, left := (100 : UInt8) } : Corpus.Job))
#guard decide ((Corpus.start ({ phase := Corpus.Phase.Done, left := (0 : UInt8) } : Corpus.Job) (254 : UInt8)) = ({ phase := Corpus.Phase.Done, left := (0 : UInt8) } : Corpus.Job))
#guard decide ((Corpus.start ({ phase := Corpus.Phase.Idle, left := (1 : UInt8) } : Corpus.Job) (255 : UInt8)) = ({ phase := Corpus.Phase.Busy, left := (255 : UInt8) } : Corpus.Job))
#guard decide ((Corpus.start ({ phase := Corpus.Phase.Busy, left := (2 : UInt8) } : Corpus.Job) (100 : UInt8)) = ({ phase := Corpus.Phase.Busy, left := (2 : UInt8) } : Corpus.Job))
#guard decide ((Corpus.start ({ phase := Corpus.Phase.Busy, left := (3 : UInt8) } : Corpus.Job) (0 : UInt8)) = ({ phase := Corpus.Phase.Busy, left := (3 : UInt8) } : Corpus.Job))
#guard decide ((Corpus.start ({ phase := Corpus.Phase.Busy, left := (127 : UInt8) } : Corpus.Job) (1 : UInt8)) = ({ phase := Corpus.Phase.Busy, left := (127 : UInt8) } : Corpus.Job))
#guard decide ((Corpus.start ({ phase := Corpus.Phase.Idle, left := (254 : UInt8) } : Corpus.Job) (2 : UInt8)) = ({ phase := Corpus.Phase.Busy, left := (2 : UInt8) } : Corpus.Job))
#guard decide ((Corpus.start ({ phase := Corpus.Phase.Done, left := (255 : UInt8) } : Corpus.Job) (3 : UInt8)) = ({ phase := Corpus.Phase.Done, left := (255 : UInt8) } : Corpus.Job))
-- tick
#guard decide ((Corpus.tick ({ phase := Corpus.Phase.Idle, left := (3 : UInt8) } : Corpus.Job)) = (({ phase := Corpus.Phase.Idle, left := (3 : UInt8) } : Corpus.Job), false))
#guard decide ((Corpus.tick ({ phase := Corpus.Phase.Done, left := (127 : UInt8) } : Corpus.Job)) = (({ phase := Corpus.Phase.Done, left := (127 : UInt8) } : Corpus.Job), false))
#guard decide ((Corpus.tick ({ phase := Corpus.Phase.Done, left := (254 : UInt8) } : Corpus.Job)) = (({ phase := Corpus.Phase.Done, left := (254 : UInt8) } : Corpus.Job), false))
#guard decide ((Corpus.tick ({ phase := Corpus.Phase.Idle, left := (255 : UInt8) } : Corpus.Job)) = (({ phase := Corpus.Phase.Idle, left := (255 : UInt8) } : Corpus.Job), false))
#guard decide ((Corpus.tick ({ phase := Corpus.Phase.Idle, left := (100 : UInt8) } : Corpus.Job)) = (({ phase := Corpus.Phase.Idle, left := (100 : UInt8) } : Corpus.Job), false))
#guard decide ((Corpus.tick ({ phase := Corpus.Phase.Busy, left := (0 : UInt8) } : Corpus.Job)) = (({ phase := Corpus.Phase.Busy, left := (255 : UInt8) } : Corpus.Job), true))
#guard decide ((Corpus.tick ({ phase := Corpus.Phase.Idle, left := (1 : UInt8) } : Corpus.Job)) = (({ phase := Corpus.Phase.Idle, left := (1 : UInt8) } : Corpus.Job), false))
#guard decide ((Corpus.tick ({ phase := Corpus.Phase.Idle, left := (2 : UInt8) } : Corpus.Job)) = (({ phase := Corpus.Phase.Idle, left := (2 : UInt8) } : Corpus.Job), false))
#guard decide ((Corpus.tick ({ phase := Corpus.Phase.Done, left := (3 : UInt8) } : Corpus.Job)) = (({ phase := Corpus.Phase.Done, left := (3 : UInt8) } : Corpus.Job), false))
#guard decide ((Corpus.tick ({ phase := Corpus.Phase.Done, left := (127 : UInt8) } : Corpus.Job)) = (({ phase := Corpus.Phase.Done, left := (127 : UInt8) } : Corpus.Job), false))
#guard decide ((Corpus.tick ({ phase := Corpus.Phase.Idle, left := (254 : UInt8) } : Corpus.Job)) = (({ phase := Corpus.Phase.Idle, left := (254 : UInt8) } : Corpus.Job), false))
#guard decide ((Corpus.tick ({ phase := Corpus.Phase.Done, left := (255 : UInt8) } : Corpus.Job)) = (({ phase := Corpus.Phase.Done, left := (255 : UInt8) } : Corpus.Job), false))
-- finished
#guard decide ((Corpus.finished ({ phase := Corpus.Phase.Idle, left := (0 : UInt8) } : Corpus.Job)) = false)
#guard decide ((Corpus.finished ({ phase := Corpus.Phase.Busy, left := (1 : UInt8) } : Corpus.Job)) = false)
#guard decide ((Corpus.finished ({ phase := Corpus.Phase.Idle, left := (2 : UInt8) } : Corpus.Job)) = false)
#guard decide ((Corpus.finished ({ phase := Corpus.Phase.Done, left := (3 : UInt8) } : Corpus.Job)) = true)
#guard decide ((Corpus.finished ({ phase := Corpus.Phase.Busy, left := (127 : UInt8) } : Corpus.Job)) = false)
#guard decide ((Corpus.finished ({ phase := Corpus.Phase.Busy, left := (254 : UInt8) } : Corpus.Job)) = false)
#guard decide ((Corpus.finished ({ phase := Corpus.Phase.Busy, left := (255 : UInt8) } : Corpus.Job)) = false)
#guard decide ((Corpus.finished ({ phase := Corpus.Phase.Idle, left := (100 : UInt8) } : Corpus.Job)) = false)
#guard decide ((Corpus.finished ({ phase := Corpus.Phase.Busy, left := (0 : UInt8) } : Corpus.Job)) = false)
#guard decide ((Corpus.finished ({ phase := Corpus.Phase.Busy, left := (1 : UInt8) } : Corpus.Job)) = false)
#guard decide ((Corpus.finished ({ phase := Corpus.Phase.Done, left := (2 : UInt8) } : Corpus.Job)) = true)
#guard decide ((Corpus.finished ({ phase := Corpus.Phase.Done, left := (3 : UInt8) } : Corpus.Job)) = true)
-- 36 vectors, 0 expected faults
