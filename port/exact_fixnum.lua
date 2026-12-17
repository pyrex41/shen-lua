-- Exact signed 62-bit values without changing ordinary Lua/Shen numbers.
local W = require("shen_jit_word")
local M, BOX, cache = {}, {}, setmetatable({}, {__mode="v"})
local SAFE = 9007199254740991
local function limbs(h)
  local r = {}; for i = 16, 1, -4 do r[#r + 1] = tonumber(h:sub(i-3, i), 16) end; return r
end
local MINW, MAXW = limbs("e000000000000000"), limbs("1fffffffffffffff")
local function clone(w) return {w[1],w[2],w[3],w[4]} end
local function cmp(a,b)
  for i=4,1,-1 do if a[i]~=b[i] then return a[i]<b[i] and -1 or 1 end end; return 0
end
local function neg(w) return W.add(W.bnot(w), W.of(1)) end
local function allowed(w)
  if w[4] >= 32768 then return cmp(w, MINW) >= 0 end
  return cmp(w, MAXW) <= 0
end
local function dec_abs(w)
  local a, out = clone(w), {}
  while a[1]~=0 or a[2]~=0 or a[3]~=0 or a[4]~=0 do
    local c=0; for i=4,1,-1 do local n=c*65536+a[i];a[i]=math.floor(n/10);c=n%10 end
    out[#out+1]=string.char(48+c)
  end
  if #out==0 then return "0" end
  local r={};for i=#out,1,-1 do r[#r+1]=out[i] end;return table.concat(r)
end
local function decimal(w) if w[4]>=32768 then return "-"..dec_abs(neg(w)) end;return dec_abs(w) end
local function value(w)
  assert(allowed(w), "exact-fixnum: outside signed 62-bit range")
  local d=decimal(w);local n=tonumber(d)
  if n and n>=-SAFE and n<=SAFE then return n end
  if cache[d] then return cache[d] end
  local x=setmetatable({word=clone(w), decimal=d},{__index=BOX});cache[d]=x;return x
end
local function parse_word(s)
  assert(type(s)=="string" and s:match("^[+-]?%d+$"), "exact-fixnum: invalid decimal")
  local negs=s:sub(1,1)=="-";local b=s:gsub("^[+-]",""):gsub("^0+","");if b=="" then b="0" end
  local lim=negs and "2305843009213693952" or "2305843009213693951"
  assert(#b<#lim or (#b==#lim and b<=lim), "exact-fixnum: outside signed 62-bit range")
  local w=W.of(0)
  for i=1,#b do
    local d=b:byte(i)-48
    -- 10*w+d, with all operations exact in 16-bit limbs.
    local a=W.add(w,w);local c=W.add(a,a);local ten=W.add(c,W.add(c,a));w=W.add(ten,W.of(d))
  end
  return negs and neg(w) or w
end
function M.is_box(x) return type(x)=="table" and getmetatable(x) and getmetatable(x).__index==BOX end
function M.from_word(w) assert(type(w)=="table" and w[4],"exact-fixnum: expected word");return value(w) end
function M.to_word(x)
  if M.is_box(x) then return clone(x.word) end
  assert(type(x)=="number" and x==math.floor(x) and x==x and x~=-math.huge and x~=math.huge and x>=-SAFE and x<=SAFE,"exact-fixnum: unsafe numeric input")
  return W.of(x)
end
function M.parse(s) return value(parse_word(s)) end
function M.decimal(x)
  if M.is_box(x) then return x.decimal end
  assert(type(x)=="number" and x==math.floor(x) and x>=-SAFE and x<=SAFE,"exact-fixnum: unsafe value")
  return string.format("%.0f",x)
end
function M.equal(a,b) return M.decimal(a)==M.decimal(b) end
function M.lt(a,b)
  local x,y=M.decimal(a),M.decimal(b);local xn,yn=x:sub(1,1)=="-",y:sub(1,1)=="-"
  if xn~=yn then return xn end;x=xn and x:sub(2) or x;y=yn and y:sub(2) or y
  if #x~=#y then return xn and #x>#y or #x<#y end;if x==y then return false end;return xn and x>y or x<y
end
local function split(s) local n=s:sub(1,1)=="-";return n,n and s:sub(2) or s end
local function acmp(a,b) if #a~=#b then return #a<#b and -1 or 1 end;return a==b and 0 or (a<b and -1 or 1) end
local function addabs(a,b)
  local i,j,c=#a,#b,0;local o={};while i>0 or j>0 or c>0 do local n=c+(i>0 and a:byte(i)-48 or 0)+(j>0 and b:byte(j)-48 or 0);o[#o+1]=string.char(48+n%10);c=math.floor(n/10);i=i-1;j=j-1 end;local r={};for k=#o,1,-1 do r[#r+1]=o[k] end;return table.concat(r)
end
local function subabs(a,b)
  local i,j,c=#a,#b,0;local o={};while i>0 do local n=a:byte(i)-48-c-(j>0 and b:byte(j)-48 or 0);if n<0 then n=n+10;c=1 else c=0 end;o[#o+1]=string.char(48+n);i=i-1;j=j-1 end;while #o>1 and o[#o]=="0" do o[#o]=nil end;local r={};for k=#o,1,-1 do r[#r+1]=o[k] end;return table.concat(r)
end
local function sadd(a,b,sub)
  local an,aa=split(M.decimal(a));local bn,bb=split(M.decimal(b));if sub then bn=not bn end;local c=acmp(aa,bb)
  if an==bn then return (an and "-" or "")..addabs(aa,bb) end;if c==0 then return "0" end;if c>0 then return (an and "-" or "")..subabs(aa,bb) end;return (bn and "-" or "")..subabs(bb,aa)
end
function M.add(a,b) return M.parse(sadd(a,b,false)) end
function M.sub(a,b) return M.parse(sadd(a,b,true)) end
function M.mul(a,b)
  local an,aa=split(M.decimal(a));local bn,bb=split(M.decimal(b));local z={}
  for i=1,#aa+#bb do z[i]=0 end
  for i=#aa,1,-1 do
    for j=#bb,1,-1 do
      local k=i+j; local n=z[k]+(aa:byte(i)-48)*(bb:byte(j)-48)
      z[k]=n%10; local c=math.floor(n/10); k=k-1
      while c>0 do n=z[k]+c;z[k]=n%10;c=math.floor(n/10);k=k-1 end
    end
  end
  local q={};for i=1,#z do q[#q+1]=string.char(48+z[i]) end;local d=table.concat(q):gsub("^0+","");if d=="" then d="0" end;return M.parse((an~=bn and d~="0" and "-" or "")..d)
end
function M.quotient(a,b)
  local an,aa=split(M.decimal(a));local bn,bb=split(M.decimal(b));assert(bb~="0","exact-fixnum: division by zero");local q,r="","0"
  for i=1,#aa do r=(r=="0" and "" or r)..aa:sub(i,i);r=r:gsub("^0+","");if r=="" then r="0" end;local d=0;while acmp(r,bb)>=0 do r=subabs(r,bb);d=d+1 end;q=q..d end
  q=q:gsub("^0+","");if q=="" then q="0" end;return M.parse((an~=bn and q~="0" and "-" or "")..q)
end
function M.remainder(a,b) local q=M.quotient(a,b);return M.sub(a,M.mul(q,b)) end
return M
