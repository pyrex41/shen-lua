-- Library-mode source adapter. Preserve original decimal tokens at the
-- input boundary. Ordinary Shen's reader and all literal strings are unchanged.
local E = require("port.exact_fixnum")
local M = {}
function M.adapt(src)
  local out, i = {}, 1
  while i <= #src do
    local start = i
    local pair = src:sub(i,i+1)
    local c = src:sub(i,i)
    if pair == "\\\\" then
      i = src:find("\n",i+2,true) or #src+1
    elseif pair == "\\*" then
      i = assert(src:find("*\\",i+2,true), "unterminated block comment")+2
    elseif c == '"' then
      i = assert(src:find('"',i+1,true), "unterminated string")+1
    elseif c:match("[%s%(%)%[%]{}|;]") then
      i = i+1
    else
      i = src:find('[%s%(%)%[%]{}|;"\\]',i+1) or #src+1
    end
    local token = src:sub(start,i-1)
    if #token >= 16 and token:match("^[+-]?%d+$") then
      -- v0.20 reads the unsigned magnitude before applying the sign.
      -- The most negative fixnum is representable, but its literal is a float.
      local magnitude = token:gsub("^[+-]?0*", "")
      if #magnitude > 19 or (#magnitude == 19 and magnitude > "2305843009213693951") then
        token = '(shen-jit.decimal-float "'..token..'")'
      elseif E.is_box(E.parse(token)) then
        token = '(shen-jit.parse-integer "'..token..'")'
      end
    end
    out[#out+1] = token
  end
  return table.concat(out)
end
function M.eval(src)
  local compiler = require("compiler")
  local old = compiler.library_numbers
  compiler.library_numbers = true
  local ok,result = pcall(require("shen").eval,src)
  compiler.library_numbers = old
  if not ok then error(result,0) end
  return result
end
function M.eval_file(path)
  local f = assert(io.open(path, "rb"))
  local text = assert(f:read("*a"))
  f:close()
  return M.eval(M.adapt(text))
end
return M
