\\ The host resolves package identifiers while reading the layer.
(map (fn systemf) [lua.beta lua.source-macro-walk lua.lambda-entry lua.checked-typecheck lua.with-source lua.dict-get lua.dict-put lua.dict-unput lua.dict-arity
                   lua.list-append lua.list-map lua.list-hash
                   lua.string-proc-nl lua.string-str-to-bytes
                   lua.reader-read-from-string lua.reader-read-from-string-unprocessed
                   lua.reader-s-exprs lua.reader-strcontents lua.reader-alphanums
                   lua.reader-whitespaces lua.reader-cons-form lua.prolog-pvar? lua.prolog-lazyderef lua.prolog-deref
                   lua.prolog-bind! lua.prolog-bindv lua.prolog-unwind
                   lua.prolog-lzy= lua.prolog-lzy=! lua.prolog-occurs-check?
                   lua.prolog-newpv lua.prolog-gc])
(put lua.checked-typecheck arity 2)
(put lua.with-source arity 2)
(put lua.dict-get arity 3)
(put lua.dict-put arity 4)
(put lua.dict-unput arity 3)
(put lua.dict-arity arity 1)
(put lua.list-append arity 2)
(put lua.list-map arity 2)
(put lua.list-hash arity 2)
(put lua.string-proc-nl arity 1)
(put lua.string-str-to-bytes arity 1)
(put lua.prolog-pvar? arity 1)
(put lua.prolog-lazyderef arity 2)
(put lua.prolog-deref arity 2)
(put lua.prolog-bind! arity 4)
(put lua.prolog-bindv arity 3)
(put lua.prolog-unwind arity 3)
(put lua.prolog-lzy= arity 4)
(put lua.prolog-lzy=! arity 4)
(put lua.prolog-occurs-check? arity 2)
(put lua.prolog-newpv arity 1)
(put lua.prolog-gc arity 2)
(set *maximum-print-sequence-size* 100000)

(define port.lower
  [define F | Rules] -> (do (set shen.*gensym* 0)
                            (shen.shendef->kldef F Rules))
  Other -> (error "unexpected layer form ~R" Other))

(define port.emit
  [] -> ""
  [X] -> (make-string "~R~%" (port.lower X))
  [X | Xs] -> (@s (make-string "~R~%~%" (port.lower X)) (port.emit Xs)))

(write-to-file "overrides.kl" (port.emit (read-file "overrides.shen")))
