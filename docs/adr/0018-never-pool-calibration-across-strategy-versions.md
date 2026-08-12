# Never pool calibration across strategy versions

Calibration results are pooled only within one strategy version, defined by model version, prompt-bundle hash, material normalization and safety-gate rules, and replay-policy version. Any component change begins a new cohort while retaining old results separately; asset class, timeframe, and market structure may become additional segments only with sufficient samples, accepting slower evidence accumulation to keep measured performance attributable to the system that produced it.
