# Never edit a reference trading plan in place

Status: superseded by ADR-0037

Reference trading plans are immutable outputs of their analysis runs. User changes create a separately identified trader plan linked to the source run with explicit differences; model and trader plans replay independently, and realized trades link only to the version the user actually adopted, preserving authorship at the cost of managing parallel plan records.
