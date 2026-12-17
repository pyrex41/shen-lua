local W = require("shen_jit_word")
local pass, fail = 0, 0
local function eq(g, w, n)
  if g == w then pass = pass + 1 else fail = fail + 1; io.write("FAIL: ", n, " got ", tostring(g), " want ", tostring(w), "\n") end
end
local function hx(g, w, n) eq(W.hex(g), w, n) end

hx(W.of(0), "0000000000000000", "zero")
hx(W.of(-1), "ffffffffffffffff", "negative one")
hx(W.add(W.of(1), W.of(-2)), "ffffffffffffffff", "addition wraps")
hx(W.sub(W.of(0), W.of(1)), "ffffffffffffffff", "subtraction wraps")
hx(W.mul(W.of(0x100000000), W.of(0x100000000)), "0000000000000000", "multiplication wraps")
hx(W.band(W.of(0xf0), W.of(0x0f)), "0000000000000000", "bit and")
hx(W.bor(W.of(0xf0), W.of(0x0f)), "00000000000000ff", "bit or")
hx(W.bxor(W.of(0xff), W.of(0x0f)), "00000000000000f0", "bit xor")
hx(W.bnot(W.of(0)), "ffffffffffffffff", "bit not")
hx(W.shl(W.of(1), -1), "8000000000000000", "negative shift count wraps")
hx(W.shr(W.of(-1), -1), "0000000000000001", "negative right shift count wraps")
hx(W.shl(W.of(1), 63), "8000000000000000", "left shift")
hx(W.shr(W.shl(W.of(1), 63), 63), "0000000000000001", "logical right shift")
hx(W.sar(W.shl(W.of(1), 63), 1), "c000000000000000", "arithmetic right shift")
hx(W.rotl(W.of(1), 63), "8000000000000000", "rotate left")
hx(W.rotr(W.of(1), 1), "8000000000000000", "rotate right")
eq(W.lt(W.of(-1), W.of(1)), true, "signed comparison")
eq(W.ult(W.of(-1), W.of(1)), false, "unsigned comparison")
eq(W.to_fixnum(W.of(-9007199254740990)), -9007199254740990, "negative exact boundary")
eq(pcall(W.to_fixnum, W.shl(W.of(1), 53)), false, "to-fixnum overflow")
io.write(string.format("shen_jit word L1: %d passed, %d failed\n", pass, fail))
os.exit(fail == 0 and 0 or 1)
