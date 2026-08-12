# Bound every continuous-tracking session

Continuous tracking is off by default and runs only as a user-authorized session for one series binding with an explicit run, token, or configured cost budget. Budget exhaustion, repeated failures, or binding faults pause the session, and application restart never resumes it automatically, accepting repeated user confirmation to prevent indefinite unattended model spending or analysis against an invalid data identity.
