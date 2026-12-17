local C = require("port.shen_jit_compat")
local oracle = {
  [0] = {1373170073, 4014398263}, [1] = {2844552795, 3528377585},
  [4] = {3213147954, 1118244122}, [31] = {3665832214, 4266067580},
  [32] = {2566494935, 2238612530}, [64] = {2861769442, 3973801632},
  [80] = {672245061, 299640769},
}
for n, pair in pairs(oracle) do
  local out = C.bytes(8); C.xxh64(out, ("a"):rep(n), 0, n, 1)
  assert(C.u32(out, 0) == pair[1] and C.u32(out, 4) == pair[2], "xxh64 length " .. n)
end
assert(C.bytes_to_string(C.u32_set(C.bytes(4), 0, 0x12345678), 0, 4) == "xV4\18")
print("shen_jit_compat_spec: ok")
