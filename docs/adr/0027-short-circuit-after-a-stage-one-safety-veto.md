# Short-circuit after a stage-one safety veto

When the stage-one program safety gate determines that the environment is ineligible for a plan, the analysis ends without calling stage two and displays a no-plan outcome attributed explicitly to the program gate. The trace records that stage two was not invoked, saving cost and preventing downstream plan generation while avoiding the false claim that a stage-two model made the decision.
