\\ Typed client checks for lib/egraph.shen and lib/egraph/smt.shen.
\\ Loaded under (tc +) and (optimise +) with -m egraph -m egraph/smt.

(define egraph-typed.run
  {--> boolean}
  -> (let G (egraph.new)
          A (egraph.add G a)
          B (egraph.add G b)
          _ (egraph.union! G A B)
          _ (egraph.rebuild! G)
       (and (egraph.equiv? G A B) (= (egraph.class-count G) 1))))

(define egraph-typed.verify
  {--> boolean}
  -> (let Good (egraph.rule "id" [+ ?x 0] ?x)
          Bad  (egraph.rule "bad" [+ ?x 1] ?x)
       (and (egraph.valid? (egraph.verify-rule Good))
            (egraph.counterexample? (egraph.verify-rule Bad)))))

\\ Saturation and extraction, a guarded rule reading its substitution, and e-matching.
(define egraph-typed.simplify
  {--> boolean}
  -> (let Rules [(egraph.rule "add0" [+ ?x 0] ?x)
                 (egraph.rule-if "sub-self" [- ?x ?y] 0
                   (/. G Sub (egraph.equiv? G (egraph.binding Sub ?x) (egraph.binding Sub ?y))))]
          G (egraph.new)
          Root (egraph.add G [+ [- a a] 0])
          _ (egraph.saturate! G Rules 10 100)
       (and (= (egraph.extract G Root (fn egraph.ast-size)) 0)
            (= (egraph.simplify [+ b 0] Rules 10 100 (fn egraph.ast-size)) b)
            (= (length (egraph.ematch G [+ ?x 0] Root)) 1))))

(define egraph-typed.all
  {--> boolean}
  -> (and (egraph-typed.run) (egraph-typed.verify) (egraph-typed.simplify)))
