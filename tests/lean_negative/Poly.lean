@[export raven_bad_poly]
def badPoly {α : Type} (a : α) : α := a

theorem badPoly_id {α : Type} (a : α) : badPoly a = a := rfl
