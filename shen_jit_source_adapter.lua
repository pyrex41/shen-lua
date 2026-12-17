-- Compatibility rewrites for the small pure-Shen subset of shen-jit's
-- module syntax. These rewrites are deliberately narrow and fail closed.
local M = {}

function M.source(name, source)
  if name == "option" then
    -- option.shen only uses the namespace/export envelope around a standard
    -- datatype. Removing the envelope keeps its constructors unqualified in
    -- the host Shen image.
    source = source:gsub("%(%s*shen%.x%.namespace%s+option%s*%(%s*export%s+t%s+some%s+none%s*%)", "")
    source = source:gsub("%)%s*$", "")
    return source
  end
  return source
end

return M
