\\ Cross-testing lib/egraph.shen and lib/egraph/smt.shen with lib/prop.shen.
\\ Generates random linear-integer ASTs, verifies the rewrite rules with egraph.verify-rules,
\\ simplifies with egraph.simplify under both ast-size and custom weighted cost functions,
\\ and checks semantic equivalence and cost monotonicity on prop.fixnum-range inputs.
\\   build/shen-jit eval -m egraph -m egraph/smt -m prop -l tests/egraph_prop.shen

(set ep.*passed* 0)
(set ep.*failed* 0)

(define ep.check
  Name Expected Got -> (if (= Expected Got)
                           (set ep.*passed* (+ 1 (value ep.*passed*)))
                           (do (output "FAIL ~A: expected ~S, got ~S~%" Name Expected Got)
                               (set ep.*failed* (+ 1 (value ep.*failed*))))))

(define ep.check-prop
  Name Res -> (if (prop.passed? Res)
                  (set ep.*passed* (+ 1 (value ep.*passed*)))
                  (do (output "FAIL ~A~%~A~%" Name (prop.format Res))
                      (set ep.*failed* (+ 1 (value ep.*failed*))))))

(define ep.elements
  Xs -> (prop.one-of (map (fn prop.constant) Xs)))

\\ ---------------------------------------------------------------------------
\\ Linear-integer AST evaluator and weighted cost functions.

(define ep.lookup
  Var [[Var Val] | _] -> Val
  Var [[Var | Val] | _] -> Val
  Var [_ | Rest] -> (ep.lookup Var Rest)
  Var [] -> 0)

(define ep.eval
  X _ -> X where (shen-jit.fixnum? X)
  X Env -> (ep.lookup X Env) where (symbol? X)
  [+ A B] Env -> (+ (ep.eval A Env) (ep.eval B Env))
  [- A B] Env -> (- (ep.eval A Env) (ep.eval B Env))
  [- A] Env -> (- 0 (ep.eval A Env))
  [* A B] Env -> (* (ep.eval A Env) (ep.eval B Env))
  Other _ -> (error "ep.eval: unexpected term ~S" Other))

(define ep.sum
  [] -> 0
  [X | Xs] -> (+ X (ep.sum Xs)))

(define ep.size
  X -> 1 where (not (cons? X))
  [_ | Args] -> (+ 1 (ep.sum (map (fn ep.size) Args))))

\\ Weighted cost: multiplication costs 5, addition/subtraction cost 2, leaves cost 1.
(define ep.no-mul-cost
  _ [] -> 1
  Op ChildCosts -> (+ (if (= Op *) 5 2) (ep.sum ChildCosts)))

(define ep.term-cost
  X -> 1 where (not (cons? X))
  [Op | Args] -> (+ (if (= Op *) 5 2) (ep.sum (map (fn ep.term-cost) Args))))

\\ ---------------------------------------------------------------------------
\\ Sound linear-integer rewrite rules verified by egraph/smt.

(set ep.*rules*
  [(egraph.rule "add-0-r"    [+ ?x 0] ?x)
   (egraph.rule "add-0-l"    [+ 0 ?x] ?x)
   (egraph.rule "sub-0"      [- ?x 0] ?x)
   (egraph.rule "sub-self"   [- ?x ?x] 0)
   (egraph.rule "mul-0-r"    [* ?x 0] 0)
   (egraph.rule "mul-0-l"    [* 0 ?x] 0)
   (egraph.rule "mul-1-r"    [* ?x 1] ?x)
   (egraph.rule "mul-1-l"    [* 1 ?x] ?x)
   (egraph.rule "mul-2-add"  [* ?x 2] [+ ?x ?x])
   (egraph.rule "add-mul-2"  [+ ?x ?x] [* ?x 2])
   (egraph.rule "add-comm"   [+ ?x ?y] [+ ?y ?x])
   (egraph.rule "add-assoc"  [+ [+ ?x ?y] ?z] [+ ?x [+ ?y ?z]])
   (egraph.rule "add-sub-r"  [- [+ ?x ?y] ?y] ?x)
   (egraph.rule "sub-add-r"  [+ [- ?x ?y] ?y] ?x)
   (egraph.rule "neg-neg"    [- [- ?x]] ?x)
   (egraph.rule "sub-to-neg" [- 0 ?x] [- ?x])])

(ep.check "all linear-integer rewrite rules verify sound under egraph/smt"
  []
  (egraph.verify-rules (value ep.*rules*)))

\\ ---------------------------------------------------------------------------
\\ Random linear-integer AST generator over {+, -, *, a, b, c, small constants}.

(define ep.var-gen
  -> (ep.elements [a b c]))

(define ep.const-gen
  -> (ep.elements [0 1 2 -1 3]))

(define ep.bin
  Op L R -> (prop.map (/. P [Op (hd P) (hd (tl P))]) (prop.tuple [L R])))

(define ep.ast-gen
  0 -> (prop.frequency [(@p 3 (ep.var-gen))
                        (@p 2 (ep.const-gen))])
  D -> (let Sub (ep.ast-gen (- D 1))
         (prop.bind (prop.fixnum-range 0 6) (/. Tag (ep.ast-by-tag Tag Sub)))))

(define ep.ast-by-tag
  0 _   -> (ep.var-gen)
  1 _   -> (ep.const-gen)
  2 Sub -> (ep.bin + Sub Sub)
  3 Sub -> (ep.bin - Sub Sub)
  4 Sub -> (prop.map (/. X [- X]) Sub)
  5 Sub -> (ep.bin * Sub (ep.const-gen))
  _ Sub -> (ep.bin * (ep.const-gen) Sub))

(define ep.env-gen
  -> (prop.map (/. T [[a | (nth 1 T)] [b | (nth 2 T)] [c | (nth 3 T)]])
       (prop.tuple [(prop.fixnum-range -500 500)
                    (prop.fixnum-range -500 500)
                    (prop.fixnum-range -500 500)])))

(define ep.all?
  _ [] -> true
  P [X | Xs] -> (if (P X) (ep.all? P Xs) false))

(ep.check-prop "egraph.simplify under ast-size preserves semantics and never grows AST"
  (prop.check-seed "egraph simplify ast-size" 5101 80
    (prop.tuple [(ep.ast-gen 3) (prop.list-of-length 5 (ep.env-gen))])
    (/. Case
      (let Ast (nth 1 Case)
           Envs (nth 2 Case)
           Simp (egraph.simplify Ast (value ep.*rules*) 8 400 (fn egraph.ast-size))
        (and (<= (ep.size Simp) (ep.size Ast))
             (ep.all? (/. Env (= (ep.eval Simp Env) (ep.eval Ast Env))) Envs))))))

(ep.check-prop "egraph.simplify under weighted cost preserves semantics and never increases cost"
  (prop.check-seed "egraph simplify weighted" 5102 60
    (prop.tuple [(ep.ast-gen 3) (prop.list-of-length 5 (ep.env-gen))])
    (/. Case
      (let Ast (nth 1 Case)
           Envs (nth 2 Case)
           Simp (egraph.simplify Ast (value ep.*rules*) 8 400 (fn ep.no-mul-cost))
        (and (<= (ep.term-cost Simp) (ep.term-cost Ast))
             (ep.all? (/. Env (= (ep.eval Simp Env) (ep.eval Ast Env))) Envs))))))

\\ ---------------------------------------------------------------------------
\\ Cross-check egraph.verify-rule counterexamples: any refuted candidate rule's model
\\ genuinely makes LHS != RHS, and any proved candidate rule agrees on sampled inputs.

(define ep.pat-gen
  0 -> (prop.frequency [(@p 3 (ep.elements [?x ?y]))
                        (@p 2 (ep.elements [0 1 2 -1]))])
  D -> (let Sub (ep.pat-gen (- D 1))
         (prop.bind (prop.fixnum-range 0 4) (/. Tag (ep.pat-by-tag Tag Sub)))))

(define ep.pat-by-tag
  0 _   -> (ep.elements [?x ?y])
  1 _   -> (ep.elements [0 1 2 -1])
  2 Sub -> (ep.bin + Sub Sub)
  3 Sub -> (ep.bin - Sub Sub)
  _ Sub -> (ep.bin * Sub (ep.elements [0 1 2 -1])))

(ep.check-prop "egraph.verify-rule counterexamples refute and valid proofs agree on inputs"
  (prop.check-seed "egraph verify-rule soundness" 5103 60
    (prop.tuple [(ep.pat-gen 2)
                 (ep.pat-gen 2)
                 (prop.list-of-length 4
                   (prop.map (/. P [[?x | (fst P)] [?y | (snd P)]])
                     (prop.pair (prop.fixnum-range -100 100) (prop.fixnum-range -100 100))))])
    (/. Case
      (let Lhs (nth 1 Case)
           Rhs (nth 2 Case)
           Envs (nth 3 Case)
           Res (egraph.verify-rule (egraph.rule "cand" Lhs Rhs))
        (cases (egraph.valid? Res)
                 (ep.all? (/. Env (= (ep.eval Lhs Env) (ep.eval Rhs Env))) Envs)
               (egraph.counterexample? Res)
                 (let M (egraph.counterexample-model Res)
                   (not (= (ep.eval Lhs M) (ep.eval Rhs M))))
               true true)))))

(output "~A passed, ~A failed~%" (value ep.*passed*) (value ep.*failed*))
