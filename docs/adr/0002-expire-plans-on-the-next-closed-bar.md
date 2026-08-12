# Expire plans on the next closed bar

A reference trading plan is current only for the analysis snapshot that produced it and becomes expired when the next bar closes for that symbol and timeframe. The product may retain expired plans for review, but must not present them as current; any future plan continuity must come from a new analysis that explicitly emits a continued plan, avoiding silent carry-forward without fill, position, or invalidation state.
