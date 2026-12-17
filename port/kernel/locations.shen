\\ Preserve the source file while a form is checked. The implementation of
\\ lua.with-source is a registered direct Lua primitive. Keeping this call in
\\ the layer makes the semantic change visible to review-kernel while leaving
\\ the hot path in Lua.
(target "load.shen")

(override load)

\\ Keep the source name around the complete load transaction. The Lua helper
\\ installs the name for the type-error locator and restores it on errors.
(define load
  File -> (lua.with-source File
            (/. Ignored
              (let TC?   (value *tc*)
                   Load  (time (load-help TC? (read-file File)))
                   Infs  (if TC? (output "~%typechecked in ~A inferences~%" (inferences)) skip)
                   loaded))))
