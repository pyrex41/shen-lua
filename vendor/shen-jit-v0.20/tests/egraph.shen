\\ Tests for lib/egraph.shen and lib/egraph/smt.shen:
\\   shen-jit eval -m egraph -m egraph/smt -l tests/egraph.shen

(set eg-test.*passed* 0)
(set eg-test.*failed* 0)

(define eg-test.pass
  -> (set eg-test.*passed* (+ 1 (value eg-test.*passed*))))

(define eg-test.fail
  Name Got -> (do (output "FAIL ~A: ~S~%" Name Got)
                  (set eg-test.*failed* (+ 1 (value eg-test.*failed*)))))

(define eg-test.check
  Name Expected Actual -> (if (= Expected Actual) (eg-test.pass) (eg-test.fail Name [Expected Actual])))

(define eg-test.refused
  Name Thunk ->
    (let Got (trap-error (do (thaw Thunk) ok) (/. E error))
      (eg-test.check Name error Got)))

\\ ---------------------------------------------------------------------------
\\ Core union-find, hashconsing, and cascading congruence closure.

(let G (egraph.new)
     A1 (egraph.add G a)
     A2 (egraph.add G a)
     B (egraph.add G b)
     FA (egraph.add G [f a])
     FB (egraph.add G [f b])
     GFA (egraph.add G [g [f a]])
     GFB (egraph.add G [g [f b]])
  (do (eg-test.check "hashcons deduplicates leaf" A1 A2)
      (eg-test.check "distinct before union" false (egraph.equiv? G GFA GFB))
      (eg-test.check "initial node count" 6 (egraph.node-count G))
      (egraph.union! G A1 B)
      (egraph.rebuild! G)
      (eg-test.check "a == b" true (egraph.equiv? G A1 B))
      (eg-test.check "f(a) == f(b)" true (egraph.equiv? G FA FB))
      (eg-test.check "g(f(a)) == g(f(b))" true (egraph.equiv? G GFA GFB))
      (eg-test.check "hashcons canonical node count" 4 (egraph.node-count G))
      (eg-test.check "live class count" 3 (egraph.class-count G))))

\\ Multi-batch stale-parent congruence closure (tests that hashcons stays strictly canonical).
(let G (egraph.new)
     X0 (egraph.add G x0)
     X1 (egraph.add G x1)
     Y0 (egraph.add G y0)
     Y1 (egraph.add G y1)
     P1 (egraph.add G [pair x1 y0])
     P2 (egraph.add G [pair x0 y1])
  (do (egraph.union! G X0 X1)
      (egraph.rebuild! G)
      (eg-test.check "batch1 still distinct" false (egraph.equiv? G P1 P2))
      (egraph.union! G Y0 Y1)
      (egraph.rebuild! G)
      (eg-test.check "batch2 merges pair(x1,y0) == pair(x0,y1)" true (egraph.equiv? G P1 P2))
      (eg-test.check "batch2 exact node count (x0,x1,y0,y1,pair)" 5 (egraph.node-count G))))

\\ A class grown by unions, each merging it into a smaller id, and another merged the other way:
\\ each keeps every node, and every parent, which congruence then merges into one class.
(define eg-test.leaves
  _ I I -> []
  G I N -> [(egraph.add G I) | (eg-test.leaves G (+ I 1) N)])

(define eg-test.chain
  _ [_] -> skip
  G [A B | Ids] -> (do (egraph.union! G A B) (eg-test.chain G [B | Ids])))

(let G (egraph.new)
     Ids (eg-test.leaves G 0 40)
     Parents (map (/. Id (egraph.add G [f Id])) Ids)
     _ (eg-test.chain G (reverse Ids))
     _ (egraph.rebuild! G)
  (do (eg-test.check "merged into smaller ids: the leaves' class and f's" 2 (egraph.class-count G))
      (eg-test.check "merged into smaller ids: the smallest is the root" 0 (egraph.find G 39))
      (eg-test.check "merged into smaller ids: every node" 40 (length (egraph.class-nodes G 0)))))

(let G (egraph.new)
     Ids (eg-test.leaves G 0 40)
     _ (eg-test.chain G Ids)
  (eg-test.check "merged into larger ids: every node" 40 (length (egraph.class-nodes G 39))))

\\ ---------------------------------------------------------------------------
\\ Cycles in e-graphs and finite-term extraction.

(let G (egraph.new)
     A (egraph.add G a)
     FA (egraph.add G [f a])
  (do (egraph.union! G A FA)
      (egraph.rebuild! G)
      (eg-test.check "cycle extracts finite minimal term" a (egraph.extract G FA (fn egraph.ast-size)))))

\\ ---------------------------------------------------------------------------
\\ Classic phase-ordering example: (/ (* a 2) 2) -> a while also representing (shl a 1).

(let Rules [(egraph.rule "mul2" [* ?x 2] [shl ?x 1])
            (egraph.rule "div-assoc" [/ [* ?x ?y] ?z] [* ?x [/ ?y ?z]])
            (egraph.rule "div-self" [/ ?x ?x] 1)
            (egraph.rule "mul1" [* ?x 1] ?x)]
     G (egraph.new)
     Root (egraph.add G [/ [* a 2] 2])
     Sat (egraph.saturate! G Rules 20 1000)
     Best (egraph.extract G Root (fn egraph.ast-size))
     Shl (egraph.add G [shl a 1])
     Mul (egraph.add G [* a 2])
  (do (eg-test.check "phase-ordering saturated" true (egraph.saturated? Sat))
      (eg-test.check "phase-ordering reason" saturated (egraph.reason Sat))
      (eg-test.check "phase-ordering extracts a" a Best)
      (eg-test.check "(* a 2) == (shl a 1)" true (egraph.equiv? G Mul Shl))))

\\ Cost-sensitive extraction: prefer shl over * vs * over shl.
(let Rules [(egraph.rule "mul2" [* ?x 2] [shl ?x 1])
            (egraph.rule "shl1" [shl ?x 1] [* ?x 2])]
     PreferShl (/. Op Cs (+ (if (= Op *) 10 1) (if (empty? Cs) 0 (+ (hd Cs) (hd (tl Cs))))))
     PreferMul (/. Op Cs (+ (if (= Op shl) 10 1) (if (empty? Cs) 0 (+ (hd Cs) (hd (tl Cs))))))
  (do (eg-test.check "cost prefers shl" [shl a 1] (egraph.simplify [* a 2] Rules 10 100 PreferShl))
      (eg-test.check "cost prefers mul" [* a 2] (egraph.simplify [shl a 1] Rules 10 100 PreferMul))))

\\ ---------------------------------------------------------------------------
\\ Repeated pattern variables, guarded rules, and dynamic rule-fn.

(let Rules [(egraph.rule "sub-self" [- ?x ?x] 0)
            (egraph.rule "add-0" [+ ?x 0] ?x)
            (egraph.rule "add-comm" [+ ?x ?y] [+ ?y ?x])]
  (do (eg-test.check "repeated var sub-self" a (egraph.simplify [+ a [- b b]] Rules 10 500 (fn egraph.ast-size)))
      (eg-test.check "non-matching sub" [- a b] (egraph.simplify [- a b] Rules 10 500 (fn egraph.ast-size)))))

\\ Guarded rule-if and e-class analysis for bottom-up constant folding!
(define eg-test.const-make
  G Enode ->
    (if (egraph.enode-leaf? Enode)
        (let A (egraph.enode-atom Enode) (if (shen-jit.fixnum? A) [const A] none))
        (let Op (egraph.enode-op Enode)
             Cs (egraph.enode-children Enode)
          (if (= (length Cs) 2)
              (let D1 (egraph.class-data G (hd Cs))
                   D2 (egraph.class-data G (hd (tl Cs)))
                (if (and (cons? D1) (cons? D2))
                    (let V1 (hd (tl D1)) V2 (hd (tl D2))
                      (cases (= Op +) [const (+ V1 V2)]
                             (= Op *) [const (* V1 V2)]
                             (= Op -) [const (- V1 V2)]
                             true none))
                    none))
              none))))

(define eg-test.const-merge
  none B -> B
  A none -> A
  A _ -> A)

(let G (egraph.new-with (fn eg-test.const-make) (fn eg-test.const-merge))
     FoldRule (egraph.rule-fn "fold-const" ?x
                (/. Gr Sub (let D (egraph.class-data Gr (egraph.binding Sub ?x))
                             (if (cons? D) (hd (tl D)) none))))
     SafeDiv (egraph.rule-if "div-self-nonzero" [/ ?x ?x] 1
               (/. Gr Sub (let D (egraph.class-data Gr (egraph.binding Sub ?x))
                            (and (cons? D) (not (= (hd (tl D)) 0))))))
     Root1 (egraph.add G [+ [* 2 [+ 3 4]] 1])
     Root2 (egraph.add G [/ [+ 2 3] 5])
     Root3 (egraph.add G [/ [- 2 2] 0])
     _ (egraph.saturate! G [FoldRule SafeDiv] 10 500)
  (do (eg-test.check "const-fold analysis" 15 (egraph.extract G Root1 (fn egraph.ast-size)))
      (eg-test.check "guarded div 5/5 -> 1" 1 (egraph.extract G Root2 (fn egraph.ast-size)))
      (eg-test.check "guarded div 0/0 NOT simplified to 1" [/ 0 0] (egraph.extract G Root3 (fn egraph.ast-size)))))

\\ ---------------------------------------------------------------------------
\\ Symbolic differentiation + e-graph simplification.

(let DiffRules [(egraph.rule "d-const" [d ?x 0] 0)
                (egraph.rule "d-var" [d ?x ?x] 1)
                (egraph.rule "d-add" [d ?x [+ ?a ?b]] [+ [d ?x ?a] [d ?x ?b]])
                (egraph.rule "d-mul" [d ?x [* ?a ?b]] [+ [* ?a [d ?x ?b]] [* [d ?x ?a] ?b]])
                (egraph.rule "add-0-r" [+ ?a 0] ?a)
                (egraph.rule "add-0-l" [+ 0 ?a] ?a)
                (egraph.rule "mul-1-r" [* ?a 1] ?a)
                (egraph.rule "mul-1-l" [* 1 ?a] ?a)
                (egraph.rule "mul-0-r" [* ?a 0] 0)
                (egraph.rule "mul-0-l" [* 0 ?a] 0)
                (egraph.rule "d-3" [d ?x 3] 0)
                (egraph.rule "add-same" [+ ?a ?a] [* 2 ?a])]
     G (egraph.new)
     Root (egraph.add G [d x [+ [* x x] [* 3 x]]])
     _ (egraph.saturate! G DiffRules 20 2000)
     Res (egraph.extract G Root (fn egraph.ast-size))
     Target (egraph.add G [+ [* 2 x] 3])
  (do (eg-test.check "d/dx (x*x + 3*x) == 2*x + 3" true (egraph.equiv? G Root Target))
      (eg-test.check "d/dx extracted size 5" true (or (= Res [+ [* 2 x] 3]) (= Res [+ [+ x x] 3])))))

\\ ---------------------------------------------------------------------------
\\ Saturation budgets: iter-limit and node-limit stop genuinely non-saturating rules cleanly,
\\ while a self-cycle (?x -> [f ?x]) saturates finitely in 2 iterations!

(let Cycle [(egraph.rule "cycle" ?x [f ?x])]
     G0 (egraph.new)
     _ (egraph.add G0 a)
     S0 (egraph.saturate! G0 Cycle 10 1000)
     Expand [(egraph.rule "grow" [g ?x] [h [g [f ?x]]])]
     G1 (egraph.new)
     _ (egraph.add G1 [g a])
     S1 (egraph.saturate! G1 Expand 3 10000)
     G2 (egraph.new)
     _ (egraph.add G2 [g a])
     S2 (egraph.saturate! G2 Expand 100 10)
  (do (eg-test.check "self-cycle saturates finitely" saturated (egraph.reason S0))
      (eg-test.check "iter-limit stops" iter-limit (egraph.reason S1))
      (eg-test.check "iter-limit count" 3 (egraph.iterations S1))
      (eg-test.check "node-limit stops" node-limit (egraph.reason S2))
      (eg-test.check "node-limit not saturated" false (egraph.saturated? S2))))

\\ ---------------------------------------------------------------------------
\\ SMT rule verification (lib/egraph/smt.shen).

(let R1 (egraph.rule "add-zero" [+ ?x 0] ?x)
     R2 (egraph.rule "dist" [* 2 [+ ?x ?y]] [+ [* 2 ?x] [* 2 ?y]])
     R3 (egraph.rule "cancel" [- [+ ?x ?y] ?y] ?x)
     RBad (egraph.rule "bad-dist" [* 2 [+ ?x ?y]] [+ [* 2 ?x] ?y])
     RCond (egraph.rule "drop-y" [+ ?x ?y] ?x)
     V1 (egraph.verify-rule R1)
     V2 (egraph.verify-rule R2)
     V3 (egraph.verify-rule R3)
     VBad (egraph.verify-rule RBad)
     VCondFail (egraph.verify-rule RCond)
     VCondOk (egraph.verify-rule-under [[= ?y 0]] RCond)
  (do (eg-test.check "add-zero valid" true (egraph.valid? V1))
      (eg-test.check "dist valid" true (egraph.valid? V2))
      (eg-test.check "cancel valid" true (egraph.valid? V3))
      (eg-test.check "bad-dist refuted" true (egraph.counterexample? VBad))
      (let M (egraph.counterexample-model VBad)
           X (smt.integer M ?x)
           Y (smt.integer M ?y)
        (eg-test.check "bad-dist model actually differs" false (= (* 2 (+ X Y)) (+ (* 2 X) Y))))
      (eg-test.check "drop-y refuted without hyp" true (egraph.counterexample? VCondFail))
      (eg-test.check "drop-y valid under y=0" true (egraph.valid? VCondOk))
      (eg-test.check "verify-rules all valid" [] (egraph.verify-rules [R1 R2 R3]))
      (eg-test.check "verify-rules catches 1 bad" 1 (length (egraph.verify-rules [R1 RBad R2])))
      (eg-test.check "?x and the atom x differ" true
                     (egraph.counterexample? (egraph.verify-rule (egraph.rule "minus-self" [- ?x x] 0))))))

\\ A fixnum and a float that = takes as one are other terms. The hashcons, a dict keyed by =, gave 2.0
\\ the class of 2, so that a simplified [fl* x 2.0] came back as [fl* x 2].
(let G (egraph.new)
     I (egraph.add G 2)
     F (egraph.add G (shen-jit.float 2))
  (do (eg-test.check "2 and 2.0 apart" false (egraph.equiv? G I F))
      (eg-test.check "2.0 twice is one" true (= F (egraph.add G (shen-jit.float 2))))
      (eg-test.check "a pattern's 2 is not 2.0" [] (egraph.ematch G 2 F))
      (eg-test.check "a pattern's 2.0 is 2.0" true (cons? (egraph.ematch G (shen-jit.float 2) F)))))
(eg-test.check "a float leaf after a fixnum stays a float" false
  (let R (egraph.simplify [pair 2 [fl* x (shen-jit.float 2)]] [] 1 100 (fn egraph.ast-size))
    (shen-jit.fixnum? (hd (tl (tl (hd (tl (tl R)))))))))

(output "~A passed, ~A failed (egraph)~%" (value eg-test.*passed*) (value eg-test.*failed*))
