(target "writer.shen")

(override proc-nl)
(define proc-nl
  X -> (lua.string-proc-nl X))
