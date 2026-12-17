\\ SMT-guided generator seeding: module prop/smt.
\\
\\ Given linear integer formulas (lib/smt.shen) and a list of variable names, generates diverse
\\ satisfying models by adding blocking clauses and randomized bound nudges so property tests over
\\ sparse preconditions do not waste trials on rejection sampling.

(shen.x.namespace prop
  (use shen-jit)
  (use smt)
  (externals [none])
  (export smt-models smt-gen)

\\ An smt.model of Vars alone, [[Var Val] ...], which smt.integer reads.
(define extract-model
  _ [] -> []
  M [V | Vs] -> [[V (smt.integer M V)] | (extract-model M Vs)])

\\ A blocking clause forbidding the exact assignment Model on Vars: [or [not [= V1 Val1]] ...].
(define block-clause
  [] -> false
  [[V Val]] -> [not [= V Val]]
  Model -> [or | (map (/. Pair [not [= (hd Pair) (hd (tl Pair))]]) Model)])

\\ Try a random bound nudge on one variable ([>= V Target] or [<= V Target]) to spread models
\\ across the feasible region; if unsat/unknown under the nudge, fall back to the base formulas.
(define solve-nudged
  Formulas TargetVar TargetDir TargetVal ->
    (let Nudge (if (= TargetDir 0) [>= TargetVar TargetVal] [<= TargetVar TargetVal])
         R (smt.check [Nudge | Formulas])
      (if (smt.sat? R) R (smt.check Formulas))))

\\ Collect up to Count distinct satisfying models for Formulas over Vars, deterministically from Seed.
(define smt-models
  Formulas Vars Seed Count ->
    (let Samples (sample Seed (* Count 3) (prop.fixnum-range -50 50))
      (collect-models Formulas Vars Count Samples 0 [])))

(define collect-models
  _ _ 0 _ _ Acc -> (reverse Acc)
  Formulas Vars N Samples Idx Acc ->
    (let NV (length Vars)
         TargetVar (if (> NV 0) (nth (+ (shen-jit.remainder Idx NV) 1) Vars) none)
         TargetVal (if (cons? Samples) (hd Samples) 0)
         RestSamples (if (cons? Samples) (tl Samples) [])
         Dir (shen-jit.remainder Idx 2)
         R (if (and (> Idx 0) (> NV 0))
               (solve-nudged Formulas TargetVar Dir TargetVal)
               (smt.check Formulas))
      (if (smt.sat? R)
          (let M (extract-model (smt.model R) Vars)
               Block (block-clause M)
            (collect-models [Block | Formulas] Vars (- N 1) RestSamples (+ Idx 1) [M | Acc]))
          (reverse Acc))))

\\ A prop generator that yields diverse satisfying models [[Var Val] ...] for Formulas over Vars.
\\ Generates up to PoolSize models once when the generator is constructed, then selects among them
\\ via choice-stream draws (so shrinking moves toward earlier, simpler models).
(define smt-gen
  Formulas Vars PoolSize ->
    (let Pool (smt-models Formulas Vars 1 PoolSize)
         _ (if (cons? Pool) true (error "prop: formulas have no satisfying model"))
         Max (- (length Pool) 1)
      (/. S (nth (+ (draw-nat S Max) 1) Pool))))

(declare smt-models [[list smt.formula] --> [[list symbol] --> [fixnum --> [fixnum --> [list smt.model]]]]])
(declare smt-gen [[list smt.formula] --> [[list symbol] --> [fixnum --> [choices --> smt.model]]]])

)
