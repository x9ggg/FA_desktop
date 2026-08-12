# Make replay exits gap-aware

Replay positions exit at an adverse opening price when a bar gaps through the stop and at a favorable opening price when it gaps through TP1; ordinary intrabar touches exit at the planned level. Primary replay P&L therefore may be worse than minus one R or better than the planned target, and remains explicitly hypothetical, avoiding the false assumption that protective or target orders always fill at their stated prices.
