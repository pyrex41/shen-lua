local P = require("boot")
P.load_kernel(false)
P.initialise()
print("trusted=" .. tostring(P.KERNEL_SOURCE_TRUSTED))
print("overrides=" .. tostring(P.NATIVE_OVERRIDES and next(P.NATIVE_OVERRIDES) ~= nil and 1 or 0))
local E = package.loaded.prolog_engine
print("prolog=" .. tostring(E ~= nil and E.P ~= nil))
