-- Private build process only. Reproduce the observable behavior of the
-- Scheme bootstrap compiler while evaluating the upstream build scripts.
-- Neither generated output nor the comparison tree is read by this driver.
assert(arg[1] == "make" or arg[1] == "make-stlib")
assert(os.getenv("SHEN_PURE_KL") == "1")
-- Use the shorter round-tripping exponent spelling for small literals.
local R=require("runtime")
local render=R.num_to_str
R.num_to_str=function(n)
 local text=render(n)
 if n~=0 and math.abs(n)<0.001 then
   for precision=0,16 do
     local short=string.format("%."..precision.."e",n):gsub("e%-0+", "e-")
     if tonumber(short)==n and #short<#text then return short end
   end
 end
 return text
end
local S=require('shen')
-- Keep the KL lambda-entry definition. Updating an arity builds a
-- lambda with fresh parameters, an observable effect during make-stlib.
S.prims.install_native_lambda_entry=function() end
S.boot{quiet=true}
local P,R=S.prims,S.runtime
local C,N,I=R.cons,R.NIL,R.intern
local function list(...)
 local t=N
 for i=select('#',...),1,-1 do t=C(select(i,...),t) end
 return t
end
local special={["if"]=true,["and"]=true,["or"]=true,["do"]=true,["trap-error"]=true}
-- The upstream host binds computed operands before later computations.
-- Generate actual KL lets to sequence them, including dynamic operators.
-- For a proper cons chain the reference emitter builds a single list call.
-- The third result records whether its tail contains a computed operand.
local function fresh(form)
 local v
 repeat v=P.F.gensym(I('arg')) until P.F.occurrences(v,form)==0
 return v
end
local function order(x)
 if not R.is_cons(x) then return x,false end
 local op=x[1]
 local name=tostring(op)
 local xs={}
 local rest=x[2]
 while R.is_cons(rest) do xs[#xs+1]=rest[1];rest=rest[2] end
 assert(rest == N, "improper KL call in bootstrap")
 if name=="cons" then
   local a,ca=order(xs[1])
   local b,cb,rest=order(xs[2])
   local more=cb
   if rest~=nil then more=rest end
   if ca and more then
     local v=fresh(x)
     return list(I('let'),v,a,list(op,v,b)),true
   end
   return list(op,a,b),true,ca or more
 elseif name=="defun" or name=="let" then
   if name=="let" then xs[2]=order(xs[2]) end
   xs[3]=order(xs[3])
 elseif name=="lambda" or name=="freeze" then
   xs[#xs]=order(xs[#xs])
   return list(op,unpack(xs)),false
 elseif name=="cond" then
   for i,p in ipairs(xs) do xs[i]=list(order(p[1]),(order(p[2][1]))) end
 elseif special[name] then
   for i,a in ipairs(xs) do xs[i]=order(a) end
 else
   local last,computed=nil,{}
   for i,a in ipairs(xs) do
     xs[i],computed[i]=order(a)
     if computed[i] then last=i end
   end
   local binds={}
   if R.is_cons(op) then
     local callee,compute=order(op)
     op=callee
     if compute and last then
       op=fresh(x)
       binds[#binds+1]={op,callee}
     end
   end
   if name=="address->" then
     local v=fresh(x)
     binds[#binds+1]={v,xs[1]}
     xs[1],computed[1]=v,false
   end
   for i=1,(last or 0)-1 do
     if computed[i] then
       local sym=fresh(x)
       binds[#binds+1]={sym,xs[i]}
       xs[i]=sym
     end
   end
   local form=list(op,unpack(xs))
   for i=#binds,1,-1 do form=list(I('let'),binds[i][1],binds[i][2],form) end
   return form,true
 end
 return list(op,unpack(xs)),true
end
-- Exercise operand ordering in isolation before either builder resets gensym.
local eval=P.eval
local function probe(src)
 local form=R.read_all(src)[1]
 return eval((order(form)))
end
assert(probe("(let X (set port.probe 0) (+ (set port.probe 2) (value port.probe)))")==4)
assert(probe("((lambda X (+ X 1)) (+ 2 3))")==6)
assert(probe("(cond (true 42) (true (simple-error \"unreachable\")))")==42)
assert(not pcall(probe, '(simple-error "bootstrap failure test")'))
assert(not pcall(order, C(I("cons"), 42)))
local pair=probe("(cons (+ 1 2) (+ 3 4))")
assert(pair[1]==3 and pair[2]==7)
assert(probe("(let A (absvector 1) (<-address (address-> A 0 (+ 2 3)) 0))")==5)
P.eval=function(x) return eval(order(x)) end
S.eval('(do (load "host-43.9.shen") (load "'..arg[1]..'.shen") ('..arg[1]..'))')
