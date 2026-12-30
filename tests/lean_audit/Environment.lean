import Lean
run_cmd Lean.Elab.Command.liftIO do
  if (← IO.getEnv "RAVEN_AUDIT_RESULTS").isSome then
    throw (IO.userError "private audit store leaked")
theorem envProof : True := True.intro
