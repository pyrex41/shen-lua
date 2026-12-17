(target "reader.shen")

(override read-from-string)
(define read-from-string
  S -> (lua.reader-read-from-string S))

(override read-from-string-unprocessed)
(define read-from-string-unprocessed
  S -> (lua.reader-read-from-string-unprocessed S))

(override str->bytes)
(define str->bytes
  S -> (lua.reader-str-to-bytes S))

(override <s-exprs>)
(define <s-exprs>
  Bytes -> (lua.reader-s-exprs Bytes))

(override <strcontents>)
(define <strcontents>
  Bytes -> (lua.reader-strcontents Bytes))

(override <alphanums>)
(define <alphanums>
  Bytes -> (lua.reader-alphanums Bytes))

(override <whitespaces>)
(define <whitespaces>
  Bytes -> (lua.reader-whitespaces Bytes))

(override cons-form)
(define cons-form
  X -> (lua.reader-cons-form X))
