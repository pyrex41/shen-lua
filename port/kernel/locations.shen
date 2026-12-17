\ Preserve the source file while a form is checked.  The implementation of
\ lua.with-source is a registered direct Lua primitive.  Keeping this call in
\ the layer makes the semantic change visible to review-kernel while leaving
\ the hot path in Lua.
(target "loading.shen")

(override load)

(define load
  File -> (lua.with-source File (original-expression)))
