(target "macros.shen")
(override source-macro-walk)
(define source-macro-walk F Form Handlers -> (lua.source-macro-walk F Form Handlers))
