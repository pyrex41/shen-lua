-- test/dict_spec.lua — the native property store (prims.lua get/put/unput/arity)
-- reads and writes the same buckets as the kernel's portable dict (dict.kl).
-- 43.5 moved bucket selection to shen.dict-index; a native that disagrees still
-- boots, but KL and native code stop seeing each other's entries. Runs on
-- whichever kernel SHEN_KERNEL selects.
--   luajit test/dict_spec.lua
local here = (arg[0]:gsub("test/[^/]*$", ""))
package.path = (here ~= "" and here or "./") .. "?.lua;" .. package.path
local shen = require("shen")
local npass, nfail = 0, 0
local function check(src, want, name)
  local ok, got = pcall(shen.eval, src)
  if ok and got == want then npass = npass + 1
  else nfail = nfail + 1; print("FAIL " .. name .. ": " .. tostring(got)) end
end

shen.boot()

-- keys that spread over buckets, at the sizes where the index rule matters
shen.eval([[
(define dict-spec.fill
  _ [] -> true
  D [K | Ks] -> (do (put K colour K D) (dict-spec.fill D Ks)))

(define dict-spec.kl-sees
  _ [] -> true
  D [K | Ks] -> (and (= K (shen.assoc-value colour (shen.<-dict D K)))
                     (dict-spec.kl-sees D Ks)))

(define dict-spec.native-sees
  _ [] -> true
  D [K | Ks] -> (and (= K (get K colour D)) (dict-spec.native-sees D Ks)))

(define shen.assoc-value
  K L -> (tl (assoc K L)))
]])

local keys = "[alpha beta gamma delta epsilon zeta eta theta a b c d e f g h]"
-- a size-1 dict is broken in the kernel's own code before 43.5, the release that
-- added shen.dict-index
local sizes = { 2, 3, 7, 64 }
if shen.prims.F["shen.dict-index"] then table.insert(sizes, 1, 1) end
for _, size in ipairs(sizes) do
  local d = "(value dict-spec.*d*)"
  shen.eval("(set dict-spec.*d* (shen.dict " .. size .. "))")
  shen.eval("(dict-spec.fill " .. d .. " " .. keys .. ")")
  check("(dict-spec.kl-sees " .. d .. " " .. keys .. ")", true,
        "size " .. size .. ": KL reads native puts")
  check("(shen.dict-count " .. d .. ")", 16, "size " .. size .. ": count")
  shen.eval("(shen.dict-> " .. d .. " iota [(@p colour iota)])")
  shen.eval("(shen.dict-> " .. d .. " kappa [[colour | kappa]])")
  check("(get kappa colour " .. d .. ")", shen.eval("kappa"),
        "size " .. size .. ": native reads a KL write")
  check("(dict-spec.native-sees " .. d .. " " .. keys .. ")", true,
        "size " .. size .. ": native reads native puts")
  shen.eval("(unput alpha colour " .. d .. ")")
  check("(trap-error (do (get alpha colour " .. d .. ") false) (/. E true))", true,
        "size " .. size .. ": unput removes")
  check("(shen.dict-count " .. d .. ")", 18, "size " .. size .. ": count after unput")
end

-- the same agreement on *property-vector*, which the kernel fills at boot
shen.eval("(put dict-spec-key colour dict-spec-val (value *property-vector*))")
check("(= dict-spec-val (shen.assoc-value colour (shen.<-dict (value *property-vector*) dict-spec-key)))",
      true, "*property-vector*: KL reads a native put")

print(("dict_spec: %d pass, %d fail"):format(npass, nfail))
os.exit(nfail == 0 and 0 or 1)
