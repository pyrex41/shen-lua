(target "reader.shen")

(override str->bytes)
(define str->bytes
  X -> (lua.string-str-to-bytes X))
