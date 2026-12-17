\\ The host resolves package identifiers while reading the layer.
(map (fn systemf) [lua.with-source lua.dict-get lua.dict-put lua.dict-unput lua.dict-arity
                   lua.reader-read-from-string lua.reader-read-from-string-unprocessed
                   lua.reader-s-exprs lua.reader-strcontents lua.reader-alphanums
                   lua.reader-whitespaces lua.reader-cons-form])
(put lua.with-source arity 2)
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
