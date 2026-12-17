\\ Keep typed input and work-through on the same live typecheck boundary as
\\ the native override. lua.checked-typecheck resolves F[shen.typecheck] at
\\ call time, so hook-enabled checks still take the kernel KL path.
(target "reader.shen")

(override input-h+)
(define input-h+
  Type Stream -> (let Mono (shen.monotype Type)
                      (let Form (read Stream)
                        (if (= false (lua.checked-typecheck Form Type))
                            (simple-error (cn "type error: "
                                              (shen.app Form
                                                (cn " is not of type "
                                                  (shen.app Type "\n" shen.r))
                                                shen.r)))
                            (eval-kl Form)))))

