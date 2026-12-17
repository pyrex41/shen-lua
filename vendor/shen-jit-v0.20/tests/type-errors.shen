\\ Type errors (lib/type-errors.shen, docs/type-errors.md): where a type error is in its file. Run
\\ from the repository's root, with te.dir a directory to write into:
\\ shen-jit eval -e '(set te.dir "build")' -l tests/type-errors.shen

(set te.passed 0)
(set te.failed 0)
(set te.file (cn (value te.dir) "/type-errors-case.shen"))

(define te.check
  Name Expected Got -> (if (= Expected Got)
                           (set te.passed (+ 1 (value te.passed)))
                           (do (output "FAIL ~A: expected ~S, got ~S~%" Name Expected Got)
                               (set te.failed (+ 1 (value te.failed))))))

\\ Load Source checked, as a file, and give the error's message.
(define te.load
  Source -> (let _ (write-to-file (value te.file) Source)
                 _ (tc +)
                 Message (trap-error (do (load (value te.file)) loaded) (/. E (error-to-string E)))
                 _ (tc -)
              Message))

\\ What the library says, after FILE:.
(define te.place
  Source Expected -> (let _ (te.load Source)
                       (te.check Source (make-string "  @ ~A:~A~%" (value te.file) Expected)
                                 (type-errors.where (value shen-jit.module.*type-failure*)))))

(module.use [type-errors])

\\ 27 failures, each at the place that a type study, which instrumented copies of the checker, gave.
(te.place "(define bad { number --> number } X -> (if (= X X) 1 (= X X)))"
  "1:54 [53,60) Expected number, but = is declared to return boolean.")
(te.place "(define bad { number --> number } X -> (let Y (= X X) (if Y 1 (= X X))))"
  "1:63 [62,69) Expected number, but = is declared to return boolean.")
(te.place "(define bad { number --> number } X -> (+ X X) where (+ X X))"
  "1:54 [53,60) Expected boolean, but + is declared to return number.")
(te.place "(define bad { number --> number } X -> (let Y (+ X X) (cn Y Y)))"
  "1:55 [54,62) Expected number, but cn is declared to return string.")
(te.place "(define bad { number --> number } X -> (+ (if true 2 3) (if 1 2 3)))"
  "1:61 [60,61) Expected boolean, found a numeric literal.c#10;    Argument 1 of if requires boolean.")
(te.place "(define bad { number --> number } X -> (+ X c#34;oopsc#34;))"
  "1:45 [44,50) Expected number, found a string literal.c#10;    Argument 2 of + requires number.")
(te.place "(define bad { number --> number } X -> (+ c#34;badc#34; c#34;badc#34;))"
  "1:43 [42,47) Expected number, found a string literal.c#10;    Argument 1 of + requires number.")
(te.place "(define bad { number --> number } X ->c#13;c#10;c#9;(let Y c#34;éc#34; (+ X c#34;éc#34;)))"
  "2:19 [58,62) Expected number, found a string literal.c#10;    Argument 2 of + requires number.")
(te.place "(define bad { number --> number } 0 -> 0 X -> (= X X))"
  "1:47 [46,53) Expected number, but = is declared to return boolean.")
(te.place "(define bad { number --> number } X -> (if true 1 2) where 1.5)"
  "1:60 [59,62) Expected boolean, found a numeric literal.")
(te.place "(define bad { number --> number } [X] -> X)"
  "1:35 [34,37)")
(te.place "(define bad {number --> number --> number} X c#34;badc#34; -> X)"
  "1:46 [45,50)")
(te.place "(define bad { number --> number } X -> (cases 1 1 true 2))"
  "1:40 [39,57) (expansion)")
(te.place "(define bad { number --> number } X -> (cases true (= X X) true 1))"
  "1:52 [51,58) Expected number, but = is declared to return boolean.")
(te.place "(+ 2 c#34;helloc#34;)"
  "1:6 [5,12) Expected number, found a string literal.c#10;    Argument 2 of + requires number.")
(te.place "(define bad {number --> boolean} X -> (= X true))"
  "1:44 [43,47) Expected number, found a boolean literal.")
(te.place "(define bad {number --> boolean} X -> (= true X))"
  "1:47 [46,47) Expected boolean, but X is bound to number.")
(te.place "(define bad { number --> number } X -> (let Y (cn c#34;ac#34; c#34;bc#34;) (+ Y 3)))"
  "1:63 [62,63) Expected number, but Y is bound to string.c#10;    Argument 1 of + requires number.")
(te.place "(define bad { number --> number } X -> (head X))"
  "1:46 [45,46) Expected (list number), but X is bound to number.")
(te.place "(define bad { number --> number } X -> (+ X))"
  "1:40 [39,44) Expected number, but + is declared to return (number --> number).")
(te.place "(define bad { number --> number } X -> (type X string))"
  "1:40 [39,54) Expected number, but the annotation specifies string.")
(te.place "(define bad { A --> A } X -> 1)"
  "1:30 [29,30)")
(te.place "(define bad { number --> number } X -> (+ X (if true 1 c#34;xc#34;)))"
  "1:56 [55,58) Expected number, found a string literal.")
(te.place "(define bad { number --> number } X -> (+ X (cn c#34;ac#34; c#34;bc#34;)))"
  "1:45 [44,56) Expected number, but cn is declared to return string.c#10;    Argument 2 of + requires number.")
(te.place "(define bad { number --> number } X -> (+ (label X) X))c#10;(define label {number --> string} X -> c#34;hic#34;)c#10;"
  "1:43 [42,51) Expected number, but label is declared to return string.c#10;    Argument 1 of + requires number.")
(te.place "(define check {number --> string --> number} X Y -> X)c#10;(define bad { number --> number } X -> (check X X))"
  "2:49 [103,104) Expected string, but X is bound to number.c#10;    Argument 2 of check requires string.")
(te.place "(define check {number --> string --> number} X Y -> X)c#10;(define bad { number --> number } X -> (check c#34;sc#34; c#34;ac#34;))"
  "2:47 [101,104) Expected number, found a string literal.c#10;    Argument 1 of check requires number.")

\\ Failures not used to tune the locator, as it placed and explained them when it was written.
(te.place "(define f {number --> string} X -> (cn c#34;ac#34; X))"
  "1:44 [43,44) Expected string, but X is bound to number.c#10;    Argument 2 of cn requires string.")
(te.place "(define f {string --> number} S -> (+ 1 (length S)))"
  "1:49 [48,49)")
(te.place "(define f {(list number) --> number} [] -> 0 [X | Y] -> (+ X (hd [Y])))"
  "1:62 [61,69)")
(te.place "(define f {(list number) --> (list string)} L -> (map (/. X (+ X 1)) L))"
  "1:61 [60,67) Expected string, but + is declared to return number.")
(te.place "(define f {number --> (number * string)} X -> (@p X X))"
  "1:53 [52,53) Expected string, but X is bound to number.")
(te.place "(define f {number --> number} X -> (let A 1 B c#34;twoc#34; (+ A B)))"
  "1:58 [57,58) Expected number, but B is bound to string.c#10;    Argument 2 of + requires number.")
(te.place "(define f {number --> number}c#10;  0 -> 1c#10;  N -> (* N (f (- N c#34;1c#34;))))"
  "3:21 [59,62) Expected number, found a string literal.c#10;    Argument 2 of - requires number.")
(te.place "(define f {number --> boolean} X -> (and (> X 0) (+ X 1)))"
  "1:50 [49,56) Expected boolean, but + is declared to return number.c#10;    Argument 2 of and requires boolean.")
(te.place "(define f {string --> string} S -> (@s S 1))"
  "1:42 [41,42) Expected string, found a numeric literal.")
(te.place "(define f {number --> number} X -> (if (> X 0) X c#34;negativec#34;))"
  "1:50 [49,59) Expected number, found a string literal.")
(te.place "(define f {(list A) --> number} L -> (hd L))"
  "1:38 [37,43)")
(te.place "(define f {number --> (list number)} X -> [X c#34;yc#34; X])"
  "1:46 [45,48) Expected number, found a string literal.")
(te.place "(define f {number --> number} X -> ((/. Y (+ Y 1)) c#34;zc#34;))"
  "1:52 [51,54) Expected number, found a string literal.")
(te.place "(define f {number --> number} X -> (+ X 1) where (cn c#34;ac#34; c#34;bc#34;))"
  "1:50 [49,61) Expected boolean, but cn is declared to return string.")
(te.place "(define g {number --> number} X -> X)c#10;(define f {string --> number} S -> (g S))"
  "2:39 [76,77) Expected number, but S is bound to string.c#10;    Argument 1 of g requires number.")
(te.place "(define f {number --> number} X -> (+ (* X 2) (- X c#34;3c#34;)))"
  "1:52 [51,54) Expected number, found a string literal.c#10;    Argument 2 of - requires number.")
(te.place "(define f {boolean --> number} B -> (if B 1 (if (not B) 2 c#34;threec#34;)))"
  "1:59 [58,65) Expected number, found a string literal.")
(te.place "(define f {number --> number} X -> (cases (> X 1) 1 (> X 2) c#34;twoc#34; true 3))"
  "1:61 [60,65) Expected number, found a string literal.")
(te.place "(shen.x.namespace who (define bad {number --> number} X -> (+ X c#34;oopsc#34;)))"
  "1:65 [64,70) Expected number, found a string literal.c#10;    Argument 2 of + requires number.")
(te.place "(shen.x.namespace whoc#10;  (define g {number --> string} X -> c#34;sc#34;)c#10;  (define bad {number --> number} X -> (+ 1 (g X))))"
  "3:45 [108,113) Expected number, but who.g is declared to return string.c#10;    Argument 2 of + requires number.")
(te.place "(shen.x.namespace whoc#10;  (define g {number --> number} X -> X)c#10;  (define bad {string --> number} S -> (g S)))"
  "3:43 [104,105) Expected number, but S is bound to string.c#10;    Argument 1 of who.g requires number.")
(te.place "(shen.x.namespace a (define f {number --> number} X -> X))c#10;(shen.x.namespace b (use a) (define bad {string --> number} S -> (+ 1 (f S))))"
  "2:71 [129,134)")
(te.place "(shen.x.namespace who (shen.x.namespace innerc#10;  (define bad {number --> boolean} X -> (and (> X 1) X))))"
  "2:54 [99,100) Expected boolean, but X is bound to number.c#10;    Argument 2 of and requires boolean.")

\\ The message is the kernel's, and the hook is set only while the checker checks a form read, not
\\ while the form evaluates.
(te.check "the kernel's message" (make-string "type error in rule 1 of bad~%") (te.load "(define bad {number --> number} X -> (+ X c#34;oopsc#34;))"))
(te.check "no hook after the load" false (value shen.*type-failure-hook*))
(te.check "a check that running code makes is not checked again" [false []]
  (let _ (set shen-jit.module.*type-failure* [])
       R (shen.typecheck [+ 1 "a"] (protect A))
    [R (value shen-jit.module.*type-failure*)]))
(te.check "a hook already set is kept" true
  (let _ (set te.events 0)
       _ (set shen-jit.module.*type-failure* [])
       _ (set shen.*type-failure-hook* (/. E (set te.events (+ 1 (value te.events)))))
       _ (te.load "(define bad {number --> number} X -> (+ X c#34;oopsc#34;))")
       _ (set shen.*type-failure-hook* false)
    (and (> (value te.events) 0) (= [] (value shen-jit.module.*type-failure*)))))

\\ A failure is placed only for its own message, and once.
(te.load "(define bad {number --> number} X -> (+ X c#34;oopsc#34;))")
(shen-jit.module.report-failure "another message" (stoutput))
(te.check "kept no longer" [] (value shen-jit.module.*type-failure*))

\\ Nothing is placed where it cannot be: an atom written at the top level, which the reader records
\\ by the list cell that holds it, or a file that changed.
(te.check "an atom at the top level" ""
  (let _ (te.load "1 : string") (type-errors.where (value shen-jit.module.*type-failure*))))
(te.check "a file that changed" ""
  (let _ (te.load "(define bad {number --> number} X -> (+ X c#34;oopsc#34;))")
       _ (write-to-file (value te.file) "")
    (type-errors.where (value shen-jit.module.*type-failure*))))

\\ What the REPL read: its text in shen.*it*, as the kernel's reader leaves it, then its check. The
\\ culprit is quoted, with a short list around an atom.
(define te.input
  Text -> (te.input-as Text (protect A)))

(define te.input-as
  Text Type -> (let _ (set shen-jit.module.*type-failure* [])
                    _ (set shen.*it* Text)
                    _ (shen-jit.module.repl-input)
                    _ (trap-error (shen-jit.module.watched (hd (read-from-string Text)) Type) (/. E skip))
                    Failure (value shen-jit.module.*type-failure*)
                 (if (cons? Failure) (type-errors.where Failure) none)))

(te.check "an expression read" (make-string "  at c#34;ac#34; in (+ 1 c#34;ac#34;): Expected number, found a string literal.~%    Argument 2 of + requires number.~%")
  (te.input "(+ 1 c#34;ac#34;)"))
(te.check "a definition read over lines" (make-string "  at X in (cn c#34;ac#34; X): Expected string, but X is bound to number.~%    Argument 2 of cn requires string.~%")
  (te.input "(define f{number --> string}c#10;  X -> (cn c#34;ac#34; X))"))
(te.check "a list not quoted when long" (make-string "  at X: Expected string, but X is bound to number.~%    Argument 2 of cn requires string.~%")
  (te.input "(define f {number --> string} X -> (cn c#34;a string long enough that the list around X is not quotedc#34; X))"))
(te.check "an atom written at the top level, which has no place" "" (te.input-as "1 : string" string))
(te.check "no hook after the REPL's check" false (value shen.*type-failure-hook*))
(te.check "a program's hook is left alone" [none kept]
  (let Own (/. E skip)
       _ (set shen.*type-failure-hook* Own)
       Placed (te.input "(+ 1 c#34;ac#34;)")
       Kept (if (= (value shen.*type-failure-hook*) Own) kept replaced)
       _ (set shen.*type-failure-hook* false)
    [Placed Kept]))

(output "~A passed, ~A failed (type-errors)~%" (value te.passed) (value te.failed))
