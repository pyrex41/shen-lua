"""Compare library arithmetic with Python integers using deterministic inputs."""
import os
import random
import subprocess

lo, hi = -(2**61), 2**61 - 1
edges = [lo, lo + 1, -(2**53), -1, 0, 1, 2**53-1, 2**53, hi-1, hi]
rng = random.Random(439)
pairs = [(a, b) for a in edges for b in edges]
pairs += [(rng.randint(lo, hi), rng.randint(lo, hi)) for _ in range(200)]
pairs += [(rng.randint(-2**31, 2**31), rng.randint(-2**31, 2**31)) for _ in range(200)]
lua = """
local E = require('port.exact_fixnum')
for line in io.lines() do
  local a,b = line:match('^(%S+) (%S+)$')
  local x,y = E.parse(a), E.parse(b)
  assert(E.decimal(x)==a and E.decimal(y)==b)
  assert(x==E.parse(a) and y==E.parse(b))
  for _,op in ipairs({'add','sub','mul','quotient','remainder'}) do
    local ok,r = pcall(E[op],x,y)
    print(ok and E.decimal(r) or 'error')
  end
  print(E.lt(x,y) and 'yes' or 'no')
end
"""
out = subprocess.run([os.getenv("LUA","luajit"), "-e", lua],
                     input="".join(f"{a} {b}\n" for a,b in pairs),
                     check=True, capture_output=True, text=True, timeout=60)
lines = iter(out.stdout.splitlines())
for a,b in pairs:
    q = (abs(a)//abs(b)) * (-1 if (a < 0) != (b < 0) else 1) if b else None
    for n in (a+b,a-b,a*b,q,a-q*b if b else None):
        want = str(n) if n is not None and lo <= n <= hi else "error"
        actual = next(lines)
        if want != actual:
            raise AssertionError((a,b,want,actual))
    if next(lines) != ("yes" if a < b else "no"):
        raise AssertionError((a,b,"ordering"))
if next(lines,None) is not None:
    raise AssertionError("unexpected output")
print(f"{len(pairs)} pairs, {len(pairs)*6} comparisons passed")
