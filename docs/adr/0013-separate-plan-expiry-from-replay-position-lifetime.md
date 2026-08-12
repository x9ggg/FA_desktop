# Separate plan expiry from replay-position lifetime

A reference plan's entry window ends at the close of the next bar: an untriggered plan expires unfilled, while a plan that triggers within the window creates an independent replay position whose original stop and targets continue to be evaluated. Later analyses neither keep the old plan current nor rewrite that replay position, separating time-sensitive entry advice from the longer observation needed to measure a hypothetical outcome.
