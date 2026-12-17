-- Disposable-process P3 trial. No normal boot loads these overrides.
local P, R, C = require("boot"), require("runtime"), require("compiler")
P.load_kernel(false)
P.initialise()
local F, nil_, cons, pair = P.F, R.NIL, R.cons, R.is_cons
assert(F.version()=="43.9" and P.KERNEL_SOURCE_TRUSTED and not os.getenv("SHEN_KL_DIR"))
local beta, walk, map = F["shen.beta"], F["shen.source-macro-walk"], F.map
local lambda, let = R.intern("lambda"), R.intern("let")
local function small(xs)
  for i=1,32 do
    if not pair(xs) then break end
    xs=xs[2]
  end
  return xs==nil_ and F.map==map
end
local function children(xs,fn,a,b,macro)
  if xs==nil_ then return nil_ end
  local y
  if macro then y=fn(a,xs[1],b) else y=fn(a,b,xs[1]) end
  return cons(y,children(xs[2],fn,a,b,macro))
end
P.defdirect("lua.beta",3,function(x,y,form)
  if F["="](x,form) then return y end
  if not pair(form) then return form end
  if form[1]==lambda or form[1]==let or not small(form) then return beta(x,y,form) end
  return children(form,F["shen.beta"],x,y,false)
end)
P.defdirect("lua.source-macro-walk",3,function(fn,form,handlers)
  if handlers==nil_ or not pair(form) or not small(form) then return walk(fn,form,handlers) end
  if pair(F["shen.source-form-handler"](form,handlers)) then return form end
  return P.APP(fn,children(form,F["shen.source-macro-walk"],fn,handlers,true))
end)
local file=assert(io.open("klambda-port/walk.kl","rb"))
local code=file:read("*a")
file:close()
for _,form in ipairs(R.read_all(code)) do
  P.load_chunk(C.compile_top(form),"@compose/walk.kl")()
end
local trial_beta, trial_walk=F["shen.beta"],F["shen.source-macro-walk"]
local function select_trial(on)
  F["shen.beta"]=on and trial_beta or beta
  F["shen.source-macro-walk"]=on and trial_walk or walk
end
local function read(s) return assert(R.read_all(s)[1]) end
local x,y,handlers=R.intern("X"),R.intern("Y"),read("((protected f))")
local function exercise(form)
  local calls={}
  local function record(a) calls[#calls+1]=a;return a end
  local b=F["shen.beta"](x,y,form)
  local m=F["shen.source-macro-walk"](record,form,handlers)
  return R.from_table({b,m,R.from_table(calls)})
end
local forms={"X","()","(lambda X X)","(lambda Z X)","(let X X X)","(protected (foo X))","(f X (g X 2))"}
for _,n in ipairs({1,31,32,33,128}) do forms[#forms+1]="("..string.rep("X ",n)..")" end
for _,s in ipairs(forms) do
  local form=read(s)
  select_trial(false)
  local expected=exercise(form)
  select_trial(true)
  assert(P.equal(expected,exercise(form)),s)
end
print("P3 differential forms",#forms)
local term=read("(f (g X 1) (h X (i X)) X)")
local function identity(a) return a end
local function measure(on)
  select_trial(on)
  local t=os.clock()
  local out
  for i=1,10000 do
    out=F["shen.source-macro-walk"](identity,F["shen.beta"](x,y,term),handlers)
  end
  local seconds=os.clock()-t
  assert(P.equal(out,read("(f (g Y 1) (h Y (i Y)) Y)")))
  return seconds
end
measure(false);measure(true)
for round=1,5 do
  local first=round%2==0
  local a=measure(first)
  local b=measure(not first)
  print(round,"KL",first and b or a,"composed",first and a or b)
end
select_trial(false)
