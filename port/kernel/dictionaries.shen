(target "dict.shen")

(target "sys.shen")

(override get)
(define get
  X P D -> (lua.dict-get X P D))

(override put)
(define put
  X P V D -> (lua.dict-put X P V D))

(override unput)
(define unput
  X P D -> (lua.dict-unput X P D))

(target "declarations.shen")

(override arity)
(define arity
  X -> (lua.dict-arity X))
