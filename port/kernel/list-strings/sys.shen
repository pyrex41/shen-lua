(target "sys.shen")

(override append)
(define append
  X Y -> (lua.list-append X Y))

(override map)
(define map
  F X -> (lua.list-map F X))

(override hash)
(define hash
  X Limit -> (lua.list-hash X Limit))
