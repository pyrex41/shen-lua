\\ Where a type error is in its file (docs/type-errors.md). While a checked file loads, the port
\\ keeps the goals that the kernel's type failure hook gives as the checker checks a failed
\\ definition or expression again (src/port/module.shen, record-failure). If that error reaches the
\\ top, the port loads this library and prints what type-errors.where says.
\\
\\ 1. Check each recorded goal again on its own, under the signatures and datatypes the checker
\\    had. The ones that fail are candidates.
\\ 2. Place a candidate in the source, read again with the kernel's source-positions extension. A
\\    pair is a subterm, by identity, of a larger goal whose shape matches one subterm of the
\\    failing rule, as the source reads after macro expansion and currying. An atom has no
\\    identity: a goal that is the last premise of its parent gets the parent's continuation,
\\    which places it as the parent's last element.
\\ 3. Report the smallest place, with what was expected there where that is clear. A curried
\\    fragment or an operator reports the application it belongs to.

(set type-errors.goals [])
(set type-errors.types [])
(set type-errors.roles [])
(set type-errors.sigf [])
(set type-errors.table [])
(set type-errors.tokens [])
(set type-errors.cursor [])
(set type-errors.datatypes [])
(set type-errors.expansion [])

\\ The last clause of each function that does not cover every input: a shape
\\ the locator does not know. Every call runs under a handler that then prints
\\ no place; falling off a function's clauses would instead ask, on standard
\\ input, whether to track it.
(define type-errors.unexpected
  F -> (simple-error (make-string "~A: unexpected input" F)))

\\ The forms of the source's bytes, unexpanded, after recording where each list
\\ was, and each atom by the list cell that holds it. The extension gives
\\ positions as the input that remains; a walk in source order turns them into
\\ offsets.
(define type-errors.read
  Bytes -> (let Read (shen.x.source-positions.read-with-positions (type-errors.unscripted Bytes))
               _ (set type-errors.table (shen.dict 1024))
               _ (set type-errors.tokens (shen.dict 1024))
               _ (set type-errors.cursor (@p Bytes 0))
               _ (type-errors.note-kids (hd Read) (hd (tl Read)))
            (hd Read)))

\\ After a #! line, as the port's reader starts.
(define type-errors.unscripted
  [35 33 | Bytes] -> (type-errors.after-line Bytes)
  Bytes -> Bytes)

(define type-errors.after-line
  [10 | Bytes] -> Bytes
  [_ | Bytes] -> (type-errors.after-line Bytes)
  [] -> []
  _ -> (type-errors.unexpected type-errors.after-line))

(define type-errors.note
  X [[] [] | Nodes] -> (do (type-errors.note-kids X Nodes) [])
  X [From To | Nodes] -> (let S (type-errors.offset From)
                              _ (type-errors.note-kids X Nodes)
                           [S (type-errors.offset To) written])
  _ _ -> (type-errors.unexpected type-errors.note))

(define type-errors.note-kids
  Cell [N | Ns] -> (let Site (type-errors.note (hd Cell) N)
                        _ (cond ((= Site []) skip)
                                ((cons? (hd Cell)) (type-errors.remember (value type-errors.table) (hd Cell) Site))
                                (true (type-errors.remember (value type-errors.tokens) Cell Site)))
                     (type-errors.note-kids (tl Cell) Ns)) where (cons? Cell)
  _ _ -> skip)

(define type-errors.offset
  Tail -> (type-errors.offset-h Tail (value type-errors.cursor)))

(define type-errors.offset-h
  Tail (@p Cell N) -> (do (set type-errors.cursor (@p Cell N)) N) where (shen-jit.same? Cell Tail)
  Tail (@p Cell N) -> (type-errors.offset-h Tail (@p (tl Cell) (+ N 1)))
  _ _ -> (type-errors.unexpected type-errors.offset-h))

\\ A structural dictionary narrows the search; identity selects.
(define type-errors.remember
  D X Site -> (shen.dict-> D X [[X | Site] | (type-errors.bucket D X)]))

(define type-errors.bucket
  D X -> (let P (shen-jit.dict-find D X) (if (cons? P) (tl P) [])))

(define type-errors.lookup
  D X -> (type-errors.lookup-h X (type-errors.bucket D X)))

(define type-errors.lookup-h
  X [[Y | Site] | _] -> Site where (shen-jit.same? X Y)
  X [_ | More] -> (type-errors.lookup-h X More)
  _ [] -> []
  _ _ -> (type-errors.unexpected type-errors.lookup-h))


\\ Checking a goal again. Unbound Prolog variables become variables again.

(define type-errors.pvars
  X Acc -> (if (element? X Acc) Acc [X | Acc]) where (shen.pvar? X)
  [X | Y] Acc -> (type-errors.pvars Y (type-errors.pvars X Acc))
  _ Acc -> Acc)

(define type-errors.var
  P -> (concat (intern "V") (shen-jit.pvar-offset P)))

(define type-errors.ground
  X -> (type-errors.var X) where (shen.pvar? X)
  [X | Y] -> [(type-errors.ground X) | (type-errors.ground Y)]
  X -> X)

(defprolog type-errors.holds
  Vs Goal <-- (shen.insert-prolog-variables Vs Goal Out) (type-errors.holds-h Out);)

(defprolog type-errors.holds-h
  (- [X _ A Hyp]) <-- (shen.system-S-h X A Hyp);)

\\ A load that fails takes back the signatures it declared, and a module
\\ its datatype rules: check under the ones the checker had.
(define type-errors.holds?
  [_ _ [X Colon A] Hyp _] ->
    (let Vs (map (fn type-errors.var) (type-errors.pvars [X A Hyp] []))
         Goal (type-errors.ground [X Colon A Hyp])
         Rules (value shen.*datatypes*)
         Signatures (value shen.*sigf*)
         _ (set shen.*datatypes* (value type-errors.datatypes))
         _ (set shen.*sigf* (value type-errors.sigf))
         R (trap-error (prolog? (type-errors.holds (receive Vs) (receive Goal))) (/. E false))
         _ (set shen.*datatypes* Rules)
         _ (set shen.*sigf* Signatures)
      R)
  _ -> (type-errors.unexpected type-errors.holds?))

\\ The source, expanded and curried as the checker sees it, each node with
\\ where it came from. A site is [Start End Kind]: written, expansion,
\\ generated, fragment or operator.

(define type-errors.site
  X Parent -> (let S (type-errors.lookup (value type-errors.table) X) (if (= S []) (type-errors.as generated Parent) S)) where (cons? X)
  _ Parent -> (type-errors.as generated Parent))

(define type-errors.as
  _ [Start End expansion] -> [Start End expansion]
  Kind [Start End _] -> [Start End Kind]
  _ [] -> []
  _ _ -> (type-errors.unexpected type-errors.as))

(define type-errors.inside?
  [S E _] [S1 E1 _] -> (and (>= S S1) (<= E E1))
  _ _ -> false)

\\ Sites of a list's elements. An atom has no identity: the reader records
\\ the list cell that holds it.
(define type-errors.kid-sites
  Cell Site -> [(type-errors.cell-site Cell Site) | (type-errors.kid-sites (tl Cell) Site)] where (cons? Cell)
  _ _ -> [])

(define type-errors.cell-site
  Cell Parent -> (type-errors.site (hd Cell) Parent) where (cons? (hd Cell))
  Cell Parent -> (let S (type-errors.lookup (value type-errors.tokens) Cell)
                   (if (= S []) (type-errors.as generated Parent) S)))

(define type-errors.filter
  _ [] -> []
  F [X | Xs] -> (if (F X) [X | (type-errors.filter F Xs)] (type-errors.filter F Xs))
  _ _ -> (type-errors.unexpected type-errors.filter))

(define type-errors.some
  _ [] -> false
  F [X | Xs] -> (or (F X) (type-errors.some F Xs))
  _ _ -> (type-errors.unexpected type-errors.some))

(define type-errors.sort
  [] -> []
  [X | Xs] -> (let Before (type-errors.filter (/. Y (< (hd Y) (hd X))) Xs)
                   After (type-errors.filter (/. Y (>= (hd Y) (hd X))) Xs)
                (append (type-errors.sort Before) [X | (type-errors.sort After)]))
  _ -> (type-errors.unexpected type-errors.sort))

\\ Expansion. A node is [x Term Site Kids], Term the expanded form, uncurried.
(define type-errors.macros
  -> (map (/. X (tl X)) (value *macros*)))

(define type-errors.expand-top
  X [] -> X
  X [F | Fs] -> (let Y (F X) (if (= X Y) (type-errors.expand-top X Fs) Y))
  _ _ -> (type-errors.unexpected type-errors.expand-top))

(define type-errors.term
  [x T _ _] -> T
  _ -> (type-errors.unexpected type-errors.term))

\\ S as written, Q as the namespace qualified it: positions come from S,
\\ names from Q.
(define type-errors.xa
  S Q Site -> [x Q Site []] where (not (cons? S))
  S Q Site -> (type-errors.xa Q Q Site) where (not (and (cons? Q) (= (length S) (length Q))))
  S Q Site -> (let Kids (type-errors.xa-kids S Q (type-errors.kid-sites S Site))
                 T (map (fn type-errors.term) Kids)
                 Y (type-errors.expand-top T (type-errors.macros))
              (if (= Y T) (type-errors.processed T Site Kids)
                  (do (set type-errors.expansion Y) (type-errors.xy Y (type-errors.as expansion Site) Kids)))))

\\ After expansion the kernel rewrites applications by arity (a partial one
\\ becomes a lambda). Use its own rewrite; what it keeps keeps its place.
(define type-errors.processed
  T Site Kids -> (let P (shen.process-application T (value type-errors.types))
                   (if (= P T) [x T Site Kids] (type-errors.xr P Site Kids)))
      where (and (cons? T) (not (shen.non-application? (hd T))) (not (= (hd T) cond)))
  T Site Kids -> [x T Site Kids])

(define type-errors.xr
  Y Site Known -> (let K (type-errors.known Y Known)
                    (cond ((cons? K) K)
                          ((cons? Y) [x Y Site (map (/. Z (type-errors.xr Z Site Known)) Y)])
                          (true [x Y Site []]))))

\\ Inside an expansion: what the macro took from its call keeps its place.
(define type-errors.xy
  Y Site Known -> (let K (type-errors.known Y Known)
                    (if (= K []) (type-errors.xy-h Y Site Known) K)))

(define type-errors.xy-h
  Y Site Known -> (let K (type-errors.atom-from Y Known) (if (= K []) [x Y Site []] K)) where (not (cons? Y))
  Y Site Known -> (let Kids (map (/. Z (type-errors.xy Z Site Known)) Y)
                       T (map (fn type-errors.term) Kids)
                       Z (type-errors.expand-top T (type-errors.macros))
                    (if (= Z T) (type-errors.processed T Site Kids)
                        (do (set type-errors.expansion Z) (type-errors.xy Z Site (append Kids Known))))))

\\ An atom has no identity, but one the call had once and the expansion has
\\ once came from there.
(define type-errors.atom-from
  Y Known -> (let Atoms (type-errors.filter (/. N (and (not (cons? (type-errors.term N))) (= (type-errors.term N) Y))) Known)
               (if (and (= (length Atoms) 1) (= (type-errors.occurrences Y (value type-errors.expansion)) 1))
                   (hd Atoms) []))
      where (not (= Y []))
  _ _ -> [])

(define type-errors.occurrences
  Y Y -> 1
  Y [X | Xs] -> (+ (type-errors.occurrences Y X) (type-errors.occurrences Y Xs))
  _ _ -> 0)

(define type-errors.known
  Y [] -> []
  Y [N | Ns] -> N where (and (cons? Y) (shen-jit.same? Y (type-errors.term N)))
  Y [_ | Ns] -> (type-errors.known Y Ns)
  _ _ -> (type-errors.unexpected type-errors.known))

(define type-errors.xa-kids
  [S | Ss] [Q | Qs] [Site | Sites] -> [(type-errors.xa S Q Site) | (type-errors.xa-kids Ss Qs Sites)]
  _ _ _ -> [])

(define type-errors.zip
  [] [] -> []
  [X | Xs] [Y | Ys] -> [(@p X Y) | (type-errors.zip Xs Ys)]
  _ _ -> (type-errors.unexpected type-errors.zip))

\\ Currying, as shen.curry does. A node is [c Shape Site Kids].
(define type-errors.shape
  [c S _ _] -> S
  _ -> (type-errors.unexpected type-errors.shape))

(define type-errors.c
  [x T Site _] -> [c T Site []] where (not (cons? T))
  [x [type X A] Site [Kt Kx Ka]] -> (let CX (type-errors.c Kx)
                                      [c [type (type-errors.shape CX) A] Site [(type-errors.c Kt) CX [c A (nth 3 Ka) []]]])
  [x [F | X] Site Kids] -> (let Cs (map (fn type-errors.c) Kids)
                             [c (map (fn type-errors.shape) Cs) Site Cs])
                           where (shen.special? F)
  [x [F | X] Site Kids] -> [c [F | X] Site []] where (shen.extraspecial? F)
  [x [F X | Xs] Site [KF | Ks]] -> (type-errors.apply (type-errors.operator (type-errors.c KF) Site) Ks Site)
  [x T Site Kids] -> (let Cs (map (fn type-errors.c) Kids) [c (map (fn type-errors.shape) Cs) Site Cs])
  _ -> (type-errors.unexpected type-errors.c))

(define type-errors.operator
  [c S _ Kids] Site -> [c S (type-errors.as operator Site) Kids]
  _ _ -> (type-errors.unexpected type-errors.operator))

(define type-errors.apply
  F [K] Site -> (let A (type-errors.c K) [c [(type-errors.shape F) (type-errors.shape A)] Site [F A]])
  F [K | Ks] Site -> (let A (type-errors.c K)
                       (type-errors.apply [c [(type-errors.shape F) (type-errors.shape A)] (type-errors.as fragment Site) [F A]] Ks Site))
  _ _ _ -> (type-errors.unexpected type-errors.apply))

(define type-errors.nodes
  [c S Site Kids] -> [[c S Site Kids] | (mapcan (fn type-errors.nodes) Kids)]
  _ -> (type-errors.unexpected type-errors.nodes))

\\ The checker's terms, with fresh terms read as the variables they replace.
(define type-errors.normal
  X -> (<-address X 1) where (shen.freshterm? X)
  [X | Y] -> [(type-errors.normal X) | (type-errors.normal Y)]
  X -> X)

\\ The failing definition in the source: its rule, as [Patterns Guard Action].
(define type-errors.rules
  [] -> []
  Xs -> (type-errors.rule Xs []))

(define type-errors.rule
  [Arrow Action Where Guard | Rest] Ps -> [[(reverse Ps) [Guard] Action] | (type-errors.rules Rest)]
      where (and (element? (fst Arrow) [-> <-]) (= (fst Where) where))
  [Arrow Action | Rest] Ps -> [[(reverse Ps) [] Action] | (type-errors.rules Rest)]
      where (element? (fst Arrow) [-> <-])
  [P | Rest] Ps -> (type-errors.rule Rest [P | Ps])
  _ _ -> (type-errors.unexpected type-errors.rule))

(define type-errors.unsigned
  [P | Xs] -> (type-errors.after-sig Xs) where (= (fst P) {)
  Xs -> Xs)

(define type-errors.after-sig
  [P | Xs] -> Xs where (= (fst P) })
  [_ | Xs] -> (type-errors.after-sig Xs)
  _ -> (type-errors.unexpected type-errors.after-sig))

\\ The parts of the source to search, as annotated nodes.
\\ Each element of the rule is (@p Written (@p Site Qualified)).
(define type-errors.parts
  Forms [type error in rule N of F] ->
    (let Found (type-errors.find F Forms)
         Def (fst Found)
         Pairs (type-errors.zip Def (type-errors.zip (type-errors.kid-sites Def (type-errors.lookup (value type-errors.table) Def)) (snd Found)))
         Rule (nth N (type-errors.rules (type-errors.unsigned (tl (tl Pairs)))))
         _ (set type-errors.roles (append (map (/. P pattern) (nth 1 Rule)) (map (/. P guard) (nth 2 Rule)) [body]))
      (map (/. P (type-errors.c (type-errors.xa (fst P) (snd (snd P)) (fst (snd P)))))
           (append (nth 1 Rule) (nth 2 Rule) [(nth 3 Rule)])))
  Forms _ -> (let Top (type-errors.filter (/. X (not (and (cons? X) (= (hd X) define)))) Forms)
                  _ (set type-errors.roles (map (/. X top) Top))
               (map (/. X (type-errors.c (type-errors.xa X X (type-errors.lookup (value type-errors.table) X)))) Top)))

\\ A definition at the top or in a namespace, as written and as the
\\ namespace qualified it. The namespace is expanded again by the kernel's
\\ own handler, which rebuilds the forms, so the two are walked side by side.
(define type-errors.find
  F Forms -> (let D (type-errors.find-in F Forms Forms)
               (if (= D []) (error "no definition of ~A in the source" F) D)))

(define type-errors.find-in
  F [[define G | Rest] | _] [[define F | QRest] | _] -> (@p [define G | Rest] [define F | QRest])
  F [[shen.x.namespace _ | Body] | Forms] [Q | Qs] ->
      (let D (type-errors.find-in F (type-errors.body Body) (type-errors.namespace Q))
        (if (= D []) (type-errors.find-in F Forms Qs) D))
  F [_ | Forms] [_ | Qs] -> (type-errors.find-in F Forms Qs)
  _ _ _ -> [])

(define type-errors.namespace
  Q -> (trap-error ((tl (assoc shen.x.namespace (value shen.*source-form-handlers*))) Q)
                   (/. E [])))

(define type-errors.body
  [[D | _] | Forms] -> (type-errors.body Forms) where (shen.x.namespaces.directive? D)
  Forms -> Forms)

\\ Placing a goal in the source.
(define type-errors.path
  T G -> [] where (shen-jit.same? T G)
  T G -> (type-errors.path-h T G 1) where (cons? G)
  _ _ -> false)

(define type-errors.path-h
  _ [] _ -> false
  T [X | Xs] I -> (let P (type-errors.path T X)
                    (if (= P false) (type-errors.path-h T Xs (+ I 1)) [I | P]))
  _ _ _ -> (type-errors.unexpected type-errors.path-h))

(define type-errors.follow
  N [] -> N
  [c _ _ Kids] [I | Is] -> (if (> I (length Kids)) false (type-errors.follow (nth I Kids) Is))
  _ _ -> (type-errors.unexpected type-errors.follow))

\\ Lambda variables the kernel generates compare by position.
(define type-errors.alpha
  X D -> (let V (concat type-errors.bound D) [lambda V (type-errors.alpha (subst V (nth 2 X) (nth 3 X)) (+ D 1))])
      where (and (cons? X) (= (hd X) lambda) (= (length X) 3) (symbol? (nth 2 X)))
  [X | Y] D -> [(type-errors.alpha X D) | (type-errors.alpha Y D)]
  X _ -> X)

(define type-errors.matches
  Shape Nodes -> (let A (type-errors.alpha Shape 0)
                   (type-errors.filter (/. N (= A (type-errors.alpha (type-errors.normal (type-errors.shape N)) 0))) Nodes)))

\\ Parts are searched in the order the checker takes them: patterns, guard,
\\ action. The first part with one match decides; two in it decide nothing.
(define type-errors.unique
  _ [] -> false
  Shape [Part | Parts] -> (let M (type-errors.matches Shape Part)
                            (cond ((= M []) (type-errors.unique Shape Parts))
                                  ((= (length M) 1) (hd M))
                                  (true false)))
  _ _ -> (type-errors.unexpected type-errors.unique))

(define type-errors.only
  Shape Parts -> (let M (type-errors.matches Shape (mapcan (/. P P) Parts))
                   (if (= (length M) 1) (hd M) false)))

(define type-errors.size
  [_ | Y] -> (+ 1 (type-errors.size Y))
  _ -> 0)

(define type-errors.locate
  G Goals Nodes -> (let T (nth 2 G)
                     (if (or (cons? T) (string? T))
                         (let L (type-errors.by-container T Goals Nodes)
                           (if (= L false) (type-errors.by-parent G Goals Nodes) L))
                         (type-errors.by-parent G Goals Nodes))))

(define type-errors.by-container
  T Goals Nodes ->
    (let Cs (mapcan (/. G (let R (nth 2 G) P (type-errors.path T R) (if (= P false) [] [[R P]]))) Goals)
         Sorted (reverse (type-errors.sort (map (/. C [(type-errors.size (hd C)) | C]) Cs)))
      (type-errors.first-container Sorted Nodes)))

(define type-errors.first-container
  [] _ -> false
  [[_ R P] | More] Nodes -> (let N (type-errors.unique (type-errors.normal R) Nodes)
                              (if (= N false) (type-errors.first-container More Nodes)
                                  (let F (type-errors.follow N P)
                                    (if (= F false) (type-errors.first-container More Nodes) F))))
  _ _ -> (type-errors.unexpected type-errors.first-container))

\\ An atom: the last element of the latest earlier goal with its continuation;
\\ otherwise the one subterm with its shape.
(define type-errors.by-parent
  [N T _ _ K] Goals Nodes ->
    (let Ps (type-errors.filter (/. G (and (< (hd G) N) (shen-jit.same? K (nth 5 G))
                               (cons? (nth 2 G)) (element? T (nth 2 G)))) Goals)
         Parent (if (= Ps []) false (hd (reverse (type-errors.sort Ps))))
      (if (= Parent false)
          (type-errors.only (type-errors.normal T) Nodes)
          (let P (type-errors.locate Parent Goals Nodes)
               I (type-errors.last-index T (nth 2 Parent) 1 0)
            (if (= P false) (type-errors.only (type-errors.normal T) Nodes) (type-errors.follow P [I])))))
  _ _ _ -> (type-errors.unexpected type-errors.by-parent))

(define type-errors.last-index
  _ [] _ Last -> Last
  T [X | Xs] I Last -> (type-errors.last-index T Xs (+ I 1) (if (= X T) I Last))
  _ _ _ _ -> (type-errors.unexpected type-errors.last-index))

\\ Reporting.
(define type-errors.span
  [c _ [S E _] _] -> (- E S)
  _ -> 1000000)

\\ The smallest place; at the same place, the goal of the written subterm
\\ rather than of a curried fragment of it, then the latest.
(define type-errors.best
  [] Best -> Best
  [X | More] [] -> (type-errors.best More X)
  [X | More] Best -> (type-errors.best More (if (type-errors.better? X Best) X Best))
  _ _ -> (type-errors.unexpected type-errors.best))

(define type-errors.better?
  [N Node _] [M Best _] -> (let A (type-errors.span Node) B (type-errors.span Best)
                             (cond ((< A B) true)
                                   ((> A B) false)
                                   ((and (type-errors.fragment? Best) (not (type-errors.fragment? Node))) true)
                                   ((and (type-errors.fragment? Node) (not (type-errors.fragment? Best))) false)
                                   (true (> N M))))
  _ _ -> (type-errors.unexpected type-errors.better?))

(define type-errors.fragment?
  [c _ [_ _ fragment] _] -> true
  _ -> false)

(define type-errors.label
  Text [c _ [S E Kind] _] ->
    (let Start (type-errors.line-start Text S)
      (make-string "~A:~A [~A,~A)~A" (type-errors.lines Text 0 S 1) (+ 1 (- S Start)) S E
                   (if (= Kind expansion) " (expansion)" "")))
  _ _ -> "no location")

(define type-errors.lines
  _ I I N -> N
  Text I S N -> (type-errors.lines Text (+ I 1) S (if (= (shen-jit.u8 Text I) 10) (+ N 1) N)))

(define type-errors.line-start
  _ 0 -> 0
  Text I -> I where (= (shen-jit.u8 Text (- I 1)) 10)
  Text I -> (type-errors.line-start Text (- I 1)))

\\ Asked of a function symbol alone, the checker's second rule for an
\\ application fails for every symbol with a signature, in good code too.
\\ The application's own goal fails when the operator is the problem.
(define type-errors.operator?
  [c _ [_ _ operator] _] -> true
  _ -> false)

(define type-errors.analyse
  Text Message Forms ->
    (let Goals (reverse (value type-errors.goals))
         _ (set type-errors.types (shen.find-types Forms))
         Nodes (map (fn type-errors.nodes) (type-errors.parts Forms Message))
         Failing (type-errors.filter (/. G (not (type-errors.holds? G))) Goals)
         Placed (mapcan (/. G (let L (type-errors.locate G Goals Nodes)
                                (if (or (= L false) (type-errors.operator? L) (not (type-errors.sited? L)))
                                    []
                                    [[(hd G) L G]]))) Failing)
         Best (type-errors.best Placed [])
      (if (= Best [])
          false
          (let Node (nth 2 Best)
            [Node (trap-error (type-errors.explain (nth 3 Best) Node Nodes) (/. E ""))
             (type-errors.container Node (mapcan (/. P P) Nodes))]))))

\\ Whether a node has a place in the source: an atom written at the top level
\\ has none, as the reader records an atom by the list cell that holds it.
(define type-errors.sited?
  [c _ [_ _ _] _] -> true
  _ -> false)

\\ The smallest written list around an atom, as [Start End], or [].
(define type-errors.container
  [c T [S E _] _] Nodes -> (type-errors.smallest S E Nodes []) where (not (cons? T))
  _ _ -> [])

(define type-errors.smallest
  _ _ [] Best -> Best
  S E [[c _ [A B written] _] | Nodes] Best ->
    (type-errors.smallest S E Nodes [A B])
      where (and (<= A S) (<= E B) (not (and (= A S) (= B E)))
                 (or (= Best []) (< (- B A) (- (nth 2 Best) (hd Best)))))
  S E [_ | Nodes] Best -> (type-errors.smallest S E Nodes Best)
  _ _ _ _ -> (type-errors.unexpected type-errors.smallest))

\\ Explanations: the expected type and what the culprit is instead, for
\\ ground, familiar types only, in a guard, an action or a top-level form,
\\ also under user datatype rules: the culprit's goal fails under them, so
\\ what it says still holds.
(define type-errors.explain
  [_ _ [T _ A] Hyps _] [c S [Start End Kind] Kids] Nodes ->
    (let Role (type-errors.role [c S [Start End Kind] Kids] Nodes (value type-errors.roles))
         D (type-errors.detail T Hyps)
      (if (and (= Kind written) (element? Role [guard body top])
               (type-errors.ground? A) (cons? D) (not (= A (hd D))))
          (cn (make-string "Expected ~R~A." A (nth 2 D))
              (type-errors.reason [c S [Start End Kind] Kids] (mapcan (/. P P) Nodes) A))
          ""))
  _ _ _ -> (type-errors.unexpected type-errors.explain))

(define type-errors.role
  N [P | Ps] [R | Rs] -> R where (type-errors.member N P)
  N [_ | Ps] [_ | Rs] -> (type-errors.role N Ps Rs)
  _ _ _ -> none)

(define type-errors.member
  _ [] -> false
  N [X | Xs] -> (or (shen-jit.same? N X) (type-errors.member N Xs))
  _ _ -> (type-errors.unexpected type-errors.member))

(define type-errors.ground?
  [list T] -> (type-errors.ground? T)
  [A --> B] -> (and (type-errors.ground? A) (type-errors.ground? B))
  T -> (element? T [number string boolean symbol]))

\\ A failed load takes back the signatures it declared. Ask the ones the
\\ checker saw.
(define type-errors.signature
  F -> (let Now (value shen.*sigf*)
            _ (set shen.*sigf* (value type-errors.sigf))
            T (trap-error (prolog? (shen.lookupsig (receive F) T) (return T)) (/. E false))
            _ (set shen.*sigf* Now)
         T))

(define type-errors.declared
  F N -> (let T (type-errors.signature F) (if (= T false) [] (type-errors.result T N))))

(define type-errors.result
  T 0 -> T
  [_ --> T] N -> (type-errors.result T (- N 1))
  _ _ -> [])

(define type-errors.uncurry
  [F X] -> (let U (type-errors.uncurry F) (if (= U false) false (append U [X]))) where (cons? F)
  [F X] -> [F X] where (and (symbol? F) (not (variable? F)) (not (shen.special? F)))
  _ -> false)

(define type-errors.bound
  T [[Y _ B] | _] -> B where (= Y T)
  T [_ | Hs] -> (type-errors.bound T Hs)
  _ _ -> [])

(define type-errors.detail
  T _ -> [number ", found a numeric literal"] where (number? T)
  T _ -> [string ", found a string literal"] where (string? T)
  T _ -> [boolean ", found a boolean literal"] where (boolean? T)
  T Hyps -> (let B (type-errors.bound T Hyps)
              (if (type-errors.ground? B) [B (make-string ", but ~A is bound to ~R" (<-address T 1) B)] []))
      where (shen.freshterm? T)
  [type _ A] _ -> (if (type-errors.ground? A) [A (make-string ", but the annotation specifies ~R" A)] [])
  [lambda Y Body] _ -> (let U (type-errors.uncurry Body)
                         (if (and (cons? U) (= Y (hd (reverse U))))
                             (type-errors.call (reverse (tl (reverse U)))) []))
  T _ -> (let U (type-errors.uncurry T) (if (= U false) [] (type-errors.call U))))

(define type-errors.call
  [F | Args] -> (let R (type-errors.declared F (length Args))
                  (if (type-errors.ground? R) [R (make-string ", but ~A is declared to return ~R" F R)] []))
  _ -> (type-errors.unexpected type-errors.call))

\\ Only when the culprit is an argument of a written call whose signature
\\ asks for exactly the expected type there.
(define type-errors.reason
  Node Nodes A -> (let P (type-errors.parent Node Nodes)
                       Callee (if (= P false) false (type-errors.callee (hd (nth 4 P)) 1))
                    (if (= Callee false) ""
                        (let F (hd Callee) N (nth 2 Callee) Arrow (type-errors.declared F (- N 1))
                          (if (and (cons? Arrow) (= (nth 2 Arrow) -->) (= (hd Arrow) A))
                              (make-string "~%    Argument ~A of ~A requires ~R." N F A) "")))))

(define type-errors.parent
  _ [] -> false
  C [P | Ps] -> P where (and (= (length (nth 4 P)) 2) (shen-jit.same? C (nth 2 (nth 4 P)))
                             (element? (nth 3 (nth 3 P)) [written fragment]))
  C [_ | Ps] -> (type-errors.parent C Ps)
  _ _ -> (type-errors.unexpected type-errors.parent))

(define type-errors.callee
  [c F _ []] N -> [F N] where (and (symbol? F) (not (variable? F)) (not (shen.special? F)))
  [c _ _ [G _]] N -> (type-errors.callee G (+ N 1))
  _ _ -> false)

\\ The failure the port kept, [Event Goals Signatures Datatypes Source], as a
\\ line to print under the checker's message and a newline, or "" where it
\\ cannot be placed. In a file, the place is "  @ FILE:LINE:COLUMN [START,END)";
\\ in what the REPL read, [input Text], "  at CULPRIT", the culprit's text. An
\\ explanation follows where there is one.
(define type-errors.where
  [Event Goals Sigf Datatypes Source] ->
    (let _ (set type-errors.goals (type-errors.numbered Goals 1 []))
         _ (set type-errors.sigf Sigf)
         _ (set type-errors.datatypes Datatypes)
         Text (type-errors.text Source)
         Found (trap-error (type-errors.analyse Text (type-errors.message Event)
                                                (type-errors.read (type-errors.bytes Text)))
                           (/. E false))
         _ (set type-errors.goals [])
      (if (= Found false) "" (type-errors.line Source Text Found)))
  _ -> (type-errors.unexpected type-errors.where))

(define type-errors.text
  [input Text] -> Text
  File -> (read-file-as-string File))

(define type-errors.line
  [input _] Text [[c _ [S E _] _] Hint Around] ->
    (make-string "  at ~A~A~A~%" (type-errors.slice Text S E) (type-errors.around Text Around)
                 (if (= Hint "") "" (cn ": " Hint)))
  File Text [Node Hint _] ->
    (make-string "  @ ~A:~A~A~%" File (type-errors.label Text Node) (if (= Hint "") "" (cn " " Hint)))
  _ _ _ -> (type-errors.unexpected type-errors.line))

\\ A list around the culprit, quoted where it is short and on one line.
(define type-errors.around
  Text [A B] -> (let Quoted (type-errors.slice Text A B)
                  (if (and (<= (- B A) 60) (not (element? 10 (type-errors.bytes Quoted))))
                      (cn " in " Quoted)
                      ""))
  _ _ -> "")

(define type-errors.slice
  Text S E -> (shen-jit.bytes->string (shen-jit.string->bytes Text) S (- E S)))

\\ Text's bytes, as a list.
(define type-errors.bytes
  Text -> (let B (shen-jit.string->bytes Text)
            (type-errors.bytes-h B (- (shen-jit.bytes-length B) 1) [])))

(define type-errors.bytes-h
  _ -1 Acc -> Acc
  B I Acc -> (type-errors.bytes-h B (- I 1) [(shen-jit.u8 B I) | Acc]))

\\ Numbered in the order they were tried, the latest first.
(define type-errors.numbered
  [] _ Acc -> Acc
  [[X A Hyps K] | Goals] N Acc ->
    (type-errors.numbered Goals (+ N 1) [[N X [X (intern ":") A] Hyps K] | Acc])
  _ _ _ -> (type-errors.unexpected type-errors.numbered))

\\ The checker's message, as the analysis reads it.
(define type-errors.message
  [shen.rule-failed F N] -> [type error in rule N of F]
  _ -> [type error])
