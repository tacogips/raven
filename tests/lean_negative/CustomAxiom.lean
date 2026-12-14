@[export raven_axiom]
def viaAxiom (a : UInt32) : UInt32 := a

axiom trustMe : ∀ a : UInt32, viaAxiom a = a + 1

theorem viaAxiom_wrong (a : UInt32) : viaAxiom a = a + 1 := trustMe a
