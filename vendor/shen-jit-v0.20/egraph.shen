\\ E-graphs and equality saturation: module egraph.
\\
\\ Represents equivalence classes of symbolic Shen terms compactly (union-find + hashcons +
\\ congruence closure), applies rewrite rules simultaneously until saturation or a budget limit,
\\ and extracts the lowest-cost equivalent term.
\\
\\ Pattern variables in rewrite rules are symbols starting with '?' (e.g., ?x, ?y).
\\
\\   (let Rules [(egraph.rule "mul2" [* ?x 2] [shl ?x 1])
\\               (egraph.rule "div-cancel" [/ [* ?x 2] 2] ?x)]
\\     (egraph.simplify [/ [* a 2] 2] Rules 20 10000 (fn egraph.ast-size)))
\\   --> a

(shen.x.namespace egraph
  (use shen-jit)
  (import struct defstruct)
  (externals [none leaf node saturated iter-limit node-limit kind-rw kind-fn])
  (export
    \\ Core e-graph operations
    t pattern graph? new new-with
    find add union! rebuild! equiv?
    class-count node-count class-nodes class-data
    \\ Rules, e-matching, saturation, extraction
    rule-t rule rule-if rule-fn rule-name rule-lhs rule-rhs
    subst binding ematch saturate!
    saturation-t saturated? reason iterations nodes classes
    extract ast-size ast-depth simplify
    \\ Helpers for e-class analyses
    enode enode-leaf? enode-atom enode-op enode-children)

\\ ---------------------------------------------------------------------------
\\ Data structures.

(defstruct eclass
  id
  (mutable nodes)
  (mutable parents)
  (mutable data))

(defstruct graph
  (mutable parent)
  (mutable classes)
  (mutable cap)
  (mutable next-id)
  (mutable hashcons)
  (mutable pending)
  (mutable unions)
  analysis)

(defstruct rule-rec
  kind
  name
  lhs
  rhs
  guard)

(defstruct saturation
  reason
  iterations
  nodes
  classes)

(define new
  -> (new-with none none))

(define new-with
  MakeFn MergeFn ->
    (let Cap 64
         Analysis (if (or (= MakeFn none) (= MergeFn none)) none [MakeFn MergeFn])
      (:graph parent <- (absvector Cap)
              classes <- (absvector Cap)
              cap <- Cap
              next-id <- 0
              hashcons <- (shen.dict 64)
              pending <- []
              unions <- 0
              analysis <- Analysis)))

\\ ---------------------------------------------------------------------------
\\ E-node helpers: leaves are [leaf Atom], compound nodes are [node Op | ChildIds].

(define enode-leaf?
  [leaf _] -> true
  _ -> false)

(define enode-atom
  [leaf X] -> X
  N -> (error "egraph: ~S is not a leaf e-node" N))

(define enode-op
  [node Op | _] -> Op
  N -> (error "egraph: ~S is not a compound e-node" N))

(define enode-children
  [node _ | Cs] -> Cs
  [leaf _] -> []
  N -> (error "egraph: ~S is not an e-node" N))

(define canon-enode
  _ [leaf X] -> [leaf X]
  _ [float-leaf X] -> [float-leaf X]
  G [node Op | Cs] -> [node Op | (canon-ids G Cs)])

\\ An e-node as the hashcons keys it. A dict's keys are the same by =, which takes 2 and 2.0 as one,
\\ but they are other terms: [fl* x 2.0] is not [fl* x 2]. So a float leaf is keyed apart, and a
\\ node, whose children are fixnums, as itself.
(define key
  [leaf X] -> [float-leaf X] where (float? X)
  Enode -> Enode)

(define float?
  X -> (and (number? X) (not (shen-jit.fixnum? X))))

\\ Whether a pattern's atom is a leaf's: the same by =, and both floats or neither.
(define same-atom?
  A B -> (and (= A B) (= (float? A) (float? B))))

(define canon-ids
  _ [] -> []
  G [C | Cs] -> [(find G C) | (canon-ids G Cs)])

\\ ---------------------------------------------------------------------------
\\ Union-find with path compression and growable arrays.

(define ensure-cap
  G -> (let Next (graph.next-id G)
            Cap (graph.cap G)
         (if (< Next Cap)
             G
             (let NewCap (* Cap 2)
                  NewP (absvector NewCap)
                  NewC (absvector NewCap)
                  _ (copy-absv (graph.parent G) NewP 0 Cap)
                  _ (copy-absv (graph.classes G) NewC 0 Cap)
                  _ (graph.parent-> G NewP)
                  _ (graph.classes-> G NewC)
                  _ (graph.cap-> G NewCap)
               G))))

(define copy-absv
  _ _ I N -> skip where (= I N)
  Src Dst I N -> (do (address-> Dst I (<-address Src I))
                     (copy-absv Src Dst (+ I 1) N)))

(define find
  G Id -> (let P (graph.parent G)
               Root (find-root P Id)
            (do (compress P Id Root) Root)))

(define find-root
  P Id -> (let Up (<-address P Id)
            (if (= Up Id) Id (find-root P Up))))

(define compress
  P Id Root -> (let Up (<-address P Id)
                 (if (= Up Root)
                     Root
                     (do (address-> P Id Root) (compress P Up Root)))))

(define class-at
  G Id -> (<-address (graph.classes G) (find G Id)))

(define class-nodes
  G Id -> (eclass.nodes (class-at G Id)))

(define class-data
  G Id -> (eclass.data (class-at G Id)))

(define class-count
  G -> (count-live (graph.parent G) 0 (graph.next-id G) 0))

(define count-live
  _ I N Acc -> Acc where (= I N)
  P I N Acc -> (count-live P (+ I 1) N (if (= (<-address P I) I) (+ Acc 1) Acc)))

(define node-count
  G -> (shen.dict-count (graph.hashcons G)))

(define equiv?
  G A B -> (= (find G A) (find G B)))

\\ ---------------------------------------------------------------------------
\\ Adding terms, merging e-classes, and rebuilding congruence closure.

(define add
  G [Op | Args] -> (let ChildIds (add-each G Args)
                     (add-enode G [node Op | ChildIds]))
      where (cons? [Op | Args])
  G Atom -> (add-enode G [leaf Atom]))

(define add-each
  _ [] -> []
  G [X | Xs] -> (let Id (add G X) [Id | (add-each G Xs)]))

(define add-enode
  G Raw ->
    (let Enode (canon-enode G Raw)
         H (graph.hashcons G)
         Key (key Enode)
         Hit (shen-jit.dict-find H Key)
      (if (cons? Hit)
          (find G (tl Hit))
          (let _ (ensure-cap G)
               Id (graph.next-id G)
               _ (graph.next-id-> G (+ Id 1))
               _ (address-> (graph.parent G) Id Id)
               Analysis (graph.analysis G)
               Data (if (= Analysis none) none ((hd Analysis) G Enode))
               Cls (:eclass id <- Id nodes <- [Enode] parents <- [] data <- Data)
               _ (address-> (graph.classes G) Id Cls)
               _ (shen.dict-> H Key Id)
               _ (register-parents G Enode Id (unique-ids (enode-children Enode) []))
            Id))))

(define unique-ids
  [] Acc -> Acc
  [X | Xs] Acc -> (unique-ids Xs (if (element? X Acc) Acc [X | Acc])))

(define register-parents
  _ _ _ [] -> skip
  G Enode PId [C | Cs] ->
    (let Cls (class-at G C)
         _ (eclass.parents-> Cls [[Enode | PId] | (eclass.parents Cls)])
      (register-parents G Enode PId Cs)))

(define union!
  G A B ->
    (let RA (find G A)
         RB (find G B)
      (if (= RA RB)
          RA
          (let Root (if (< RA RB) RA RB)
               Child (if (< RA RB) RB RA)
               C1 (<-address (graph.classes G) Root)
               C2 (<-address (graph.classes G) Child)
               _ (address-> (graph.parent G) Child Root)
               _ (eclass.nodes-> C1 (join (eclass.nodes C2) (eclass.nodes C1)))
               _ (eclass.nodes-> C2 [])
               _ (eclass.parents-> C1 (join (eclass.parents C2) (eclass.parents C1)))
               _ (eclass.parents-> C2 [])
               Analysis (graph.analysis G)
               _ (if (= Analysis none)
                     skip
                     (eclass.data-> C1 ((hd (tl Analysis)) (eclass.data C1) (eclass.data C2))))
               _ (graph.pending-> G [Root | (graph.pending G)])
               _ (graph.unions-> G (+ (graph.unions G) 1))
            Root))))

\\ Two lists as one, the shorter copied in front of the other. The root keeps the smaller id, so
\\ the class merged in may be the larger: walking the two together finds the shorter as soon as it
\\ ends, and a union costs what the smaller class holds, however the ids lie.
(define join
  A B -> (if (shorter? A B) (append A B) (append B A)))

(define shorter?
  [] _ -> true
  _ [] -> false
  [_ | A] [_ | B] -> (shorter? A B))

\\ Congruence closure: drain pending e-classes until fixpoint, then ensure hashcons is strictly
\\ canonical (merging any newly-discovered congruences and repeating if needed).
(define rebuild!
  G -> (let HadPending (cons? (graph.pending G))
            _ (rebuild-pending G)
         (if HadPending
             (do (clean-hashcons G)
                 (if (cons? (graph.pending G)) (rebuild! G) (dedup-all-live G)))
             G)))

(define rebuild-pending
  G -> (let Pending (graph.pending G)
         (if (empty? Pending)
             G
             (let _ (graph.pending-> G [])
                  Todo (unique-canon G Pending [])
                  _ (repair-each G Todo)
               (rebuild-pending G)))))

(define clean-hashcons
  G -> (let H (graph.hashcons G)
            Entries (dict-to-pairs H)
         (clean-hashcons-entries G H Entries)))

(define clean-hashcons-entries
  _ _ [] -> skip
  G H [[K | V] | Rest] ->
    (let C (canon-enode G K)
         RV (find G V)
      (if (= C K)
          (do (if (= RV V) skip (shen.dict-> H K RV))
              (clean-hashcons-entries G H Rest))
          (do (shen.dict-rm H K)
              (let Hit (shen-jit.dict-find H C)
                   Merged (if (cons? Hit) (union! G RV (tl Hit)) RV)
                   _ (shen.dict-> H C Merged)
                (clean-hashcons-entries G H Rest))))))

(define dedup-all-live
  G -> (let Live (live-ids (graph.parent G) 0 (graph.next-id G) [])
         (do (dedup-classes G Live) G)))

(define dedup-classes
  _ [] -> skip
  G [Id | Ids] -> (let Cls (<-address (graph.classes G) Id)
                       _ (eclass.nodes-> Cls (dedup-enodes G (eclass.nodes Cls) (shen.dict 16) []))
                    (dedup-classes G Ids)))

(define unique-canon
  _ [] Acc -> Acc
  G [Id | Ids] Acc -> (let R (find G Id)
                        (unique-canon G Ids (if (element? R Acc) Acc [R | Acc]))))

(define repair-each
  _ [] -> skip
  G [Id | Ids] -> (do (repair! G (find G Id)) (repair-each G Ids)))

(define repair!
  G Id ->
    (let Cls (<-address (graph.classes G) Id)
         H (graph.hashcons G)
         Parents (eclass.parents Cls)
         \\ Pass 1: re-canonicalize parents in hashcons.
         _ (rehash-parents G H Parents)
         \\ Pass 2: deduplicate parents and merge congruent parent e-classes.
         NewParents (shen.dict 16)
         _ (merge-parents G H NewParents Parents)
         DedupParents (dict-to-pairs NewParents)
         _ (eclass.parents-> Cls DedupParents)
         \\ Canonicalize and deduplicate this class's own e-node list.
         _ (eclass.nodes-> Cls (dedup-enodes G (eclass.nodes Cls) (shen.dict 16) []))
         \\ Propagate analysis data upward if an analysis is installed.
         Analysis (graph.analysis G)
         _ (if (= Analysis none) skip (propagate-analysis G Analysis DedupParents))
      skip))

(define rehash-parents
  _ _ [] -> skip
  G H [[Enode | PId] | Rest] ->
    (do (shen.dict-rm H Enode)
        (shen.dict-> H (canon-enode G Enode) (find G PId))
        (rehash-parents G H Rest)))

(define merge-parents
  _ _ _ [] -> skip
  G H NewParents [[Enode | PId] | Rest] ->
    (let Canon (canon-enode G Enode)
         P (find G PId)
         Hit (shen-jit.dict-find NewParents Canon)
         Merged (if (cons? Hit) (union! G P (tl Hit)) P)
         _ (shen.dict-> NewParents Canon Merged)
         _ (shen.dict-> H Canon Merged)
      (merge-parents G H NewParents Rest)))

(define dict-to-pairs
  D -> (shen.dict-fold (/. K V Acc [[K | V] | Acc]) D []))

(define dedup-enodes
  _ [] _ Acc -> (reverse Acc)
  G [E | Es] Seen Acc ->
    (let C (canon-enode G E)
      (if (cons? (shen-jit.dict-find Seen (key C)))
          (dedup-enodes G Es Seen Acc)
          (do (shen.dict-> Seen (key C) true) (dedup-enodes G Es Seen [C | Acc])))))

(define propagate-analysis
  _ _ [] -> skip
  G [MakeFn MergeFn] [[Canon | PId] | Rest] ->
    (let P (find G PId)
         PCls (<-address (graph.classes G) P)
         Old (eclass.data PCls)
         Cand (MakeFn G Canon)
         Next (MergeFn Old Cand)
         _ (if (= Old Next)
               skip
               (do (eclass.data-> PCls Next)
                   (graph.pending-> G [P | (graph.pending G)])))
      (propagate-analysis G [MakeFn MergeFn] Rest)))

\\ ---------------------------------------------------------------------------
\\ Pattern variables, rules, and e-matching.

\\ Pattern variables are symbols starting with '?' (ASCII 63) and at least 2 bytes long.
(define pvar?
  X -> (and (symbol? X)
            (let S (str X)
              (and (> (shen-jit.bytes-length S) 1) (= (shen-jit.u8 S 0) 63)))))

(define rule
  Name Lhs Rhs -> (:rule-rec kind <- kind-rw name <- Name lhs <- Lhs rhs <- Rhs guard <- none))

(define rule-if
  Name Lhs Rhs Guard -> (:rule-rec kind <- kind-rw name <- Name lhs <- Lhs rhs <- Rhs guard <- Guard))

(define rule-fn
  Name Lhs RhsFn -> (:rule-rec kind <- kind-fn name <- Name lhs <- Lhs rhs <- RhsFn guard <- none))

(define rule-name R -> (rule-rec.name R))
(define rule-lhs  R -> (rule-rec.lhs R))
(define rule-rhs  R -> (rule-rec.rhs R))

\\ Match Pattern at e-class Id, returning a list of substitutions [[?var | ClassId] ...].
(define ematch
  G Pat Id -> (ematch-pat G Pat (find G Id) [[]]))

(define ematch-pat
  _ _ _ [] -> []
  G Pat Id Substs -> (ematch-var G Pat Id Substs []) where (pvar? Pat)
  G [Op | SubPats] Id Substs ->
    (ematch-nodes G Op SubPats (length SubPats) (eclass.nodes (class-at G Id)) Substs [])
  G Atom Id Substs ->
    (if (has-leaf? Atom (eclass.nodes (class-at G Id))) Substs []))

(define ematch-var
  _ _ _ [] Acc -> (reverse Acc)
  G Var Id [Sub | Rest] Acc ->
    (let Found (assoc Var Sub)
      (if (cons? Found)
          (if (= (find G (tl Found)) Id)
              (ematch-var G Var Id Rest [Sub | Acc])
              (ematch-var G Var Id Rest Acc))
          (ematch-var G Var Id Rest [[[Var | Id] | Sub] | Acc]))))

(define has-leaf?
  _ [] -> false
  Atom [[leaf X] | _] -> true where (same-atom? Atom X)
  Atom [_ | Rest] -> (has-leaf? Atom Rest))

(define ematch-nodes
  _ _ _ _ [] _ Acc -> Acc
  G Op SubPats Arity [[node Op2 | Cs] | Rest] Substs Acc ->
    (let Matched (if (and (= Op Op2) (= (length Cs) Arity))
                     (ematch-args G SubPats Cs Substs)
                     [])
      (ematch-nodes G Op SubPats Arity Rest Substs (append Matched Acc)))
  G Op SubPats Arity [_ | Rest] Substs Acc ->
    (ematch-nodes G Op SubPats Arity Rest Substs Acc))

(define ematch-args
  _ [] [] Substs -> Substs
  _ _ _ [] -> []
  G [P | Ps] [C | Cs] Substs ->
    (ematch-args G Ps Cs (ematch-pat G P (find G C) Substs)))

\\ The e-class a substitution binds a pattern variable to.
(define binding
  Sub Var -> (let Found (assoc Var Sub)
               (if (cons? Found) (tl Found) (error "egraph: unbound pattern variable ~S" Var))))

\\ Instantiate RHS pattern under substitution Sub, adding nodes into G.
(define instantiate
  G Pat Sub -> (find G (binding Sub Pat)) where (pvar? Pat)
  G [Op | Args] Sub -> (let Cs (instantiate-each G Args Sub)
                         (add-enode G [node Op | Cs]))
  G Atom _ -> (add-enode G [leaf Atom]))

(define instantiate-each
  _ [] _ -> []
  G [A | As] Sub -> (let Id (instantiate G A Sub) [Id | (instantiate-each G As Sub)]))

\\ ---------------------------------------------------------------------------
\\ Bounded equality saturation.

(define saturated? R -> (= (saturation.reason R) saturated))
(define reason     R -> (saturation.reason R))
(define iterations R -> (saturation.iterations R))
(define nodes      R -> (saturation.nodes R))
(define classes    R -> (saturation.classes R))

(define saturate!
  G Rules MaxIters MaxNodes ->
    (do (rebuild! G)
        (saturate-loop G Rules 0 MaxIters MaxNodes)))

(define saturate-loop
  G _ Iter MaxIters _ ->
    (:saturation reason <- iter-limit iterations <- Iter nodes <- (node-count G) classes <- (class-count G))
      where (>= Iter MaxIters)
  G _ Iter _ MaxNodes ->
    (:saturation reason <- node-limit iterations <- Iter nodes <- (node-count G) classes <- (class-count G))
      where (>= (node-count G) MaxNodes)
  G Rules Iter MaxIters MaxNodes ->
    (let BeforeUnions (graph.unions G)
         BeforeNodes (node-count G)
         Live (live-ids (graph.parent G) 0 (graph.next-id G) [])
         \\ Read phase: collect all [Rule RootId Subst] matches before mutating G.
         Matches (collect-rule-matches G Rules Live [])
         \\ Write phase: apply matches up to MaxNodes.
         HitLimit (apply-matches G Matches MaxNodes)
         _ (rebuild! G)
         AfterUnions (graph.unions G)
         AfterNodes (node-count G)
         NextIter (+ Iter 1)
      (cases HitLimit
               (:saturation reason <- node-limit iterations <- NextIter nodes <- AfterNodes classes <- (class-count G))
             (and (= BeforeUnions AfterUnions) (= BeforeNodes AfterNodes))
               (:saturation reason <- saturated iterations <- NextIter nodes <- AfterNodes classes <- (class-count G))
             true
               (saturate-loop G Rules NextIter MaxIters MaxNodes))))

(define live-ids
  _ I N Acc -> (reverse Acc) where (= I N)
  P I N Acc -> (live-ids P (+ I 1) N (if (= (<-address P I) I) [I | Acc] Acc)))

(define collect-rule-matches
  _ [] _ Acc -> Acc
  G [Rule | Rules] Live Acc ->
    (collect-rule-matches G Rules Live (collect-for-rule G Rule (rule-rec.lhs Rule) Live Acc)))

(define collect-for-rule
  _ _ _ [] Acc -> Acc
  G Rule Lhs [Id | Ids] Acc ->
    (let Substs (ematch G Lhs Id)
      (collect-for-rule G Rule Lhs Ids (push-matches Rule Id Substs Acc))))

(define push-matches
  _ _ [] Acc -> Acc
  Rule Id [Sub | Subs] Acc -> (push-matches Rule Id Subs [[Rule Id Sub] | Acc]))

(define apply-matches
  _ [] _ -> false
  G _ MaxNodes -> true where (>= (node-count G) MaxNodes)
  G [[Rule Id Sub] | Rest] MaxNodes ->
    (let Kind (rule-rec.kind Rule)
         Guard (rule-rec.guard Rule)
         _ (if (= Kind kind-fn)
               (let Res ((rule-rec.rhs Rule) G Sub)
                 (if (= Res none) skip (union! G Id (add G Res))))
               (if (or (= Guard none) (Guard G Sub))
                   (union! G Id (instantiate G (rule-rec.rhs Rule) Sub))
                   skip))
      (apply-matches G Rest MaxNodes)))

\\ ---------------------------------------------------------------------------
\\ Bottom-up fixpoint extraction.

(define ast-size
  _ ChildCosts -> (+ 1 (sum-fixnums ChildCosts 0)))

(define ast-depth
  _ [] -> 1
  _ ChildCosts -> (+ 1 (max-fixnums ChildCosts 0)))

(define sum-fixnums
  [] Acc -> Acc
  [X | Xs] Acc -> (sum-fixnums Xs (+ Acc X)))

(define max-fixnums
  [] Acc -> Acc
  [X | Xs] Acc -> (max-fixnums Xs (if (> X Acc) X Acc)))

(define extract
  G Id CostFn ->
    (let _ (rebuild! G)
         Root (find G Id)
         Live (live-ids (graph.parent G) 0 (graph.next-id G) [])
         Best (shen.dict (if (> (length Live) 16) (* (length Live) 2) 32))
         _ (extract-fixpoint G Live CostFn Best)
         Hit (shen-jit.dict-find Best Root)
      (if (cons? Hit)
          (build-term G Root Best)
          (error "egraph: no finite term in e-class ~S" Root))))

(define extract-fixpoint
  G Live CostFn Best ->
    (if (extract-pass G Live CostFn Best false)
        (extract-fixpoint G Live CostFn Best)
        Best))

(define extract-pass
  _ [] _ _ Changed -> Changed
  G [Id | Ids] CostFn Best Changed ->
    (let Ch (extract-class G Id (eclass.nodes (<-address (graph.classes G) Id)) CostFn Best Changed)
      (extract-pass G Ids CostFn Best Ch)))

(define extract-class
  _ _ [] _ _ Changed -> Changed
  G Id [Enode | Es] CostFn Best Changed ->
    (let Costs (child-costs G (enode-children Enode) Best [])
      (if (= Costs none)
          (extract-class G Id Es CostFn Best Changed)
          (let Op (if (enode-leaf? Enode) (enode-atom Enode) (enode-op Enode))
               C (CostFn Op Costs)
               Hit (shen-jit.dict-find Best Id)
               Better (or (empty? Hit) (< C (hd (tl Hit))))
               _ (if Better (shen.dict-> Best Id [C Enode]) skip)
            (extract-class G Id Es CostFn Best (or Changed Better))))))

(define child-costs
  _ [] _ Acc -> (reverse Acc)
  G [C | Cs] Best Acc ->
    (let Hit (shen-jit.dict-find Best (find G C))
      (if (cons? Hit)
          (child-costs G Cs Best [(hd (tl Hit)) | Acc])
          none)))

(define build-term
  G Id Best ->
    (let Enode (hd (tl (tl (shen-jit.dict-find Best (find G Id)))))
      (if (enode-leaf? Enode)
          (enode-atom Enode)
          [(enode-op Enode) | (build-children G (enode-children Enode) Best)])))

(define build-children
  _ [] _ -> []
  G [C | Cs] Best -> [(build-term G C Best) | (build-children G Cs Best)])

(define simplify
  Term Rules MaxIters MaxNodes CostFn ->
    (let G (new)
         Root (add G Term)
         _ (saturate! G Rules MaxIters MaxNodes)
      (extract G Root CostFn)))

\\ ---------------------------------------------------------------------------
\\ Types and declarations for typed clients.

(datatype t
  X : graph;
  __________________
  X : (- t);

  X : rule-rec;
  __________________
  X : (- rule-t);

  X : saturation;
  __________________
  X : (- saturation-t);

  X : symbol;
  __________________
  X : (- pattern);

  X : fixnum;
  __________________
  X : (- pattern);

  X : string;
  __________________
  X : (- pattern);

  X : boolean;
  __________________
  X : (- pattern);

  Op : symbol; Args : (list pattern);
  ___________________________________
  [Op | Args] : (- pattern);)

\\ A substitution, [[?var | ClassId] ...], and an e-node are read through binding and the enode-
\\ functions. An analysis's data has no type here: new-with, class-data and rule-rhs, which gives a
\\ rule-fn's function, are for untyped code.
(declare new [--> t])
(declare graph? [A --> boolean])
(declare class-nodes [t --> [fixnum --> [list enode]]])
(declare enode-leaf? [enode --> boolean])
(declare enode-atom [enode --> pattern])
(declare enode-op [enode --> symbol])
(declare enode-children [enode --> [list fixnum]])
(declare find [t --> [fixnum --> fixnum]])
(declare add [t --> [pattern --> fixnum]])
(declare union! [t --> [fixnum --> [fixnum --> fixnum]]])
(declare rebuild! [t --> t])
(declare equiv? [t --> [fixnum --> [fixnum --> boolean]]])
(declare class-count [t --> fixnum])
(declare node-count [t --> fixnum])
(declare rule [string --> [pattern --> [pattern --> rule-t]]])
(declare rule-if [string --> [pattern --> [pattern --> [[t --> [subst --> boolean]] --> rule-t]]]])
(declare rule-fn [string --> [pattern --> [[t --> [subst --> pattern]] --> rule-t]]])
(declare rule-name [rule-t --> string])
(declare rule-lhs [rule-t --> pattern])
(declare binding [subst --> [symbol --> fixnum]])
(declare ematch [t --> [pattern --> [fixnum --> [list subst]]]])
(declare saturate! [t --> [[list rule-t] --> [fixnum --> [fixnum --> saturation-t]]]])
(declare saturated? [saturation-t --> boolean])
(declare reason [saturation-t --> symbol])
(declare iterations [saturation-t --> fixnum])
(declare nodes [saturation-t --> fixnum])
(declare classes [saturation-t --> fixnum])
(declare ast-size [A --> [[list fixnum] --> fixnum]])
(declare ast-depth [A --> [[list fixnum] --> fixnum]])
(declare extract [t --> [fixnum --> [[pattern --> [[list fixnum] --> fixnum]] --> pattern]]])
(declare simplify [pattern --> [[list rule-t] --> [fixnum --> [fixnum --> [[pattern --> [[list fixnum] --> fixnum]] --> pattern]]]]])

(preclude [eclass.%match graph.%match rule-rec.%match saturation.%match])

)
