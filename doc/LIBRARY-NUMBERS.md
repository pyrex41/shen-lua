# Library integers on LuaJIT

Ordinary Shen uses doubles. Changing all numbers would change equality,
hashing, compiler fast paths and Lua interop. The checked-integer API
continues to reject inputs outside its safe range.

Loading the optional Shen/JIT libraries installs process-wide arithmetic
dispatch for opaque large integers. Ordinary numeric operands keep their
original operations. Use a fresh process for independent client runs.
The library source reader adapts large signed decimal expression literals
to parse calls before Shen reads them. It is intended for executable
library expressions. Quoted data, numeric patterns, arbitrary macros and
FASL persistence of opaque values have not been qualified.

The exact range is −2^61 through 2^61−1. Outside ±(2^53−1), values use four
16-bit limbs. This costs allocation and additional arithmetic. An already
rounded double cannot recover its digits. Pass original decimal text to
json.number followed by json.integer, or use shen-jit.parse-integer.
fx->number rejects unsafe conversion. Ordinary inline arithmetic on two
unboxed operands still follows Lua semantics. Use checked fx operations
when an intermediate can exceed the safe range.

Library adapters cover integer operations, property generator bounds,
JSON decimal conversion and codec span checks. The library compiler sends numeric operations through the primitive table
to distinguish integral floats and preserve signed zero. Its scope ends
when reader.eval returns or raises. Ordinary compiled clients retain their
original fast paths. Use reader.eval(reader.adapt(source)) for compatibility
expressions. A complete numeric model remains unverified, especially nested
equality, dictionary hashing, mixed large integers and doubles, and float
formatting for large exponents.
The Python oracle checks arithmetic only. It does not qualify Shen/JIT
semantics, hashing or all client libraries.

## Grammar compatibility

The loader substitutes a fresh gensym prefix at one checked site in
grammar.skip-bytes. On 43.9 the original protected N captured the skip
expression, passing a list to gensym. Upstream files remain unchanged.
Sealing is enforced for live eval-kl definitions. Unsealing a name permits
module retries. Previously compiled callers remain late-bound in Lua.
Upstream sealed call slots, image restoration and FASL replay are unverified.
