# Never fail over models within an analysis run

A provider failure terminates the current analysis run rather than silently switching models. If the user chooses another model, Finance Agent creates a linked alternative-model run from the same snapshot under the new strategy version, preserving failure provenance and calibration ownership at the cost of requiring explicit recovery.
