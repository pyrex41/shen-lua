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

\\ Route typed work-through through the single live typecheck boundary. The
\\ Lua primitive resolves F[shen.typecheck] at call time, preserving native,
\\ hook-routed KL, and custom-kernel dispatch semantics.
(override work-through)
(define work-through
  [] -> []
  [Form Colon Type | More] ->
    (let Inferred (lua.checked-typecheck Form Type)
      (if (= Inferred false)
          (type-error)
          (let Value (eval-kl (shen->kl Form))
            (let _ (output "~S : ~R~%" Value (pretty-type Inferred))
              (work-through More))))) where (= Colon (intern ":"))
  [Form | More] -> (work-through [Form (intern ":") (protect A) | More])
  _ -> (simple-error "implementation error in shen.work-through"))
