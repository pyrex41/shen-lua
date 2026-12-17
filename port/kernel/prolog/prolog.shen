(target "prolog.shen")

(override pvar?)
(define pvar?
  X -> (lua.prolog-pvar? X))

(override lazyderef)
(define lazyderef
  X V -> (lua.prolog-lazyderef X V))

(override deref)
(define deref
  X V -> (lua.prolog-deref X V))

(override bind!)
(define bind!
  X Y V C -> (lua.prolog-bind! X Y V C))

(override bindv)
(define bindv
  X Y V -> (lua.prolog-bindv X Y V))

(override unwind)
(define unwind
  X V R -> (lua.prolog-unwind X V R))

(override lzy=)
(define lzy=
  X Y V C -> (lua.prolog-lzy= X Y V C))

(override lzy=!)
(define lzy=!
  X Y V C -> (lua.prolog-lzy=! X Y V C))

(override occurs-check?)
(define occurs-check?
  X Y -> (lua.prolog-occurs-check? X Y))

(override newpv)
(define newpv
  V -> (lua.prolog-newpv V))

(override gc)
(define gc
  V X -> (lua.prolog-gc V X))
