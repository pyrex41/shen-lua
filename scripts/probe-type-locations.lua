local d=require("type_locations"); local s=require("shen"); local P=s.prims; local R=s.runtime
local f=assert(io.open("test/fixtures/type-error-location-ok.shen","wb"));f:write("(define location-ok {number --> number} X -> X)\n");f:close()
local keys={"shen.*tc*","shen-jit.module.*checking-file*","shen.*type-failure-hook*","shen-jit.module.*type-failure*","shen-jit.module.*failure-goals*","*checking-file*"};local old={};for _,k in ipairs(keys) do old[k]=P.GLOBALS[k] end;local orig=P.F["shen.typecheck"]
local v,e,w=d.load("test/fixtures/type-error-location-ok.shen"); print("success",v,e,w,P.F["shen.typecheck"]==orig)
local called=0; local hook=function(_)called=called+1 end;P.GLOBALS["shen.*type-failure-hook*"]=hook; local _,e2,w2=d.load("test/fixtures/type-error-location.shen");print("prehook",e2 and true,w2,called,P.GLOBALS["shen.*type-failure-hook*"]==hook)
for _,k in ipairs(keys) do print("restore",k,P.GLOBALS[k]==old[k]) end
