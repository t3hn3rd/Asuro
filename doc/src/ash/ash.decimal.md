# ash.decimal

Provides portable fractional numeric parsing, formatting, comparison, rounding and arithmetic using a signed 64-bit coefficient and a decimal scale from zero to eighteen. The coefficient and scale represent coefficient divided by ten to the scale. Operations use checked integer arithmetic and avoid dependence on an FPU or host runtime. Division computes decimal digits up to the represented precision and rounds to the nearest representable result with midpoint-to-even rounding. Values outside the supported coefficient and scale produce a failure.

Fractional and exponent literals, decimal casts and mixed integer/fractional calculations share this implementation. The initial double, float and single casts use the same portable decimal representation. Binary floating-point semantics, wider decimal coefficients, special IEEE values and broader numeric conversion remain compatibility work.
