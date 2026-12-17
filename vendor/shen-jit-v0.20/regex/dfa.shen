\\ Bounded immutable eager DFA builder (forward anchored, forward unanchored leftmost-first,
\\ and reverse greedy) over equivalence-classed byte alphabets.
\\ Part of module regex (lib/regex.shenmod).

(shen.x.namespace regex
  (use shen-jit)
  (externals [none])

(define max-dfa-states -> 512)
(define dfa-dead -> 65535)

\\ Epsilon-closure of an ordered list of NFA states.
\\ Preserves priority order (out1 before out2).
\\ When StopOnMatch is true (leftmost-first find), hitting OP_MATCH stops exploring any
\\ lower-priority states, guaranteeing exact leftmost-first greedy/non-greedy/alternation semantics.
\\ Returns [Accept? ActiveList] where ActiveList contains only OP_BYTE/OP_CLASS states in priority order.
(define eps-close
  Nfa Seeds StopOnMatch Vis Gen ->
    (eps-close-list Nfa Seeds StopOnMatch Vis Gen false []))

(define eps-close-list
  _ [] _ _ _ AccFlag Active -> [AccFlag (reverse Active)]
  Nfa [S | Rest] StopOnMatch Vis Gen AccFlag Active ->
    (let R (eps-close-one Nfa S StopOnMatch Vis Gen AccFlag Active)
         Flag1 (nth 1 R)
         Act1 (nth 2 R)
      (if (and StopOnMatch Flag1)
          [true (reverse Act1)]
          (eps-close-list Nfa Rest StopOnMatch Vis Gen Flag1 Act1))))

(define eps-close-one
  _ S _ _ _ AccFlag Active -> [AccFlag Active] where (< S 0)
  Nfa S StopOnMatch Vis Gen AccFlag Active ->
    (if (= (<-address Vis S) Gen)
        [AccFlag Active]
        (do (address-> Vis S Gen)
            (let Op (<-address (nfa-prog.ops Nfa) S)
              (eps-close-op Op Nfa S StopOnMatch Vis Gen AccFlag Active)))))

(define eps-close-op
  0 _ _ _ _ _ _ Active -> [true Active]                                   \\ OP_MATCH
  1 _ S _ _ _ AccFlag Active -> [AccFlag [S | Active]]                    \\ OP_BYTE
  2 _ S _ _ _ AccFlag Active -> [AccFlag [S | Active]]                    \\ OP_CLASS
  3 Nfa S StopOnMatch Vis Gen AccFlag Active ->                           \\ OP_SPLIT
    (let R1 (eps-close-one Nfa (<-address (nfa-prog.out1 Nfa) S) StopOnMatch Vis Gen AccFlag Active)
         Flag1 (nth 1 R1)
         Act1 (nth 2 R1)
      (if (and StopOnMatch Flag1)
          [true Act1]
          (eps-close-one Nfa (<-address (nfa-prog.out2 Nfa) S) StopOnMatch Vis Gen Flag1 Act1)))
  4 Nfa S StopOnMatch Vis Gen AccFlag Active ->                           \\ OP_SAVE
    (eps-close-one Nfa (<-address (nfa-prog.out1 Nfa) S) StopOnMatch Vis Gen AccFlag Active)
  6 Nfa S StopOnMatch Vis Gen AccFlag Active ->                           \\ OP_JMP
    (eps-close-one Nfa (<-address (nfa-prog.out1 Nfa) S) StopOnMatch Vis Gen AccFlag Active)
  _ _ _ _ _ _ AccFlag Active -> [AccFlag Active])

\\ Compute next active NFA state seeds when consuming Byte from Active list.
(define step-nfa-byte
  _ [] _ -> []
  Nfa [S | Rest] Byte ->
    (let Op (<-address (nfa-prog.ops Nfa) S)
         Arg (<-address (nfa-prog.args Nfa) S)
         Hit (if (= Op 1) (= Arg Byte) (bs-has? Arg Byte))
      (if Hit
          [(<-address (nfa-prog.out1 Nfa) S) | (step-nfa-byte Nfa Rest Byte)]
          (step-nfa-byte Nfa Rest Byte))))

\\ Build a bounded eager DFA from Nfa.
\\ Returns a dfa-table struct or none if state count exceeds (max-dfa-states).
(define build-dfa
  Nfa NumClasses ClassMap ClassReps Unanchored? StopOnMatch ->
    (let NStates (nfa-prog.num-states Nfa)
         Vis (make-zero-absvector NStates)
         GenBox (address-> (absvector 1) 0 1)
         StartRes (eps-close Nfa [(nfa-prog.start Nfa)] StopOnMatch Vis (next-gen GenBox))
         StartAcc (nth 1 StartRes)
         StartKey [StartAcc StartAcc | (nth 2 StartRes)]
         StateMap (shen.dict 64)
         _ (shen.dict-> StateMap StartKey 0)
         StatesVec (absvector (max-dfa-states))
         _ (address-> StatesVec 0 StartKey)
         TransRows (absvector (max-dfa-states))
         AcceptVec (absvector (max-dfa-states))
         _ (address-> AcceptVec 0 (if StartAcc 1 0))
         Total (dfa-bfs Nfa NumClasses ClassReps Unanchored? StopOnMatch Vis GenBox
                        StateMap StatesVec TransRows AcceptVec 0 1)
      (if (= Total -1)
          none
          (pack-dfa-table Total NumClasses ClassMap TransRows AcceptVec))))

(define make-zero-absvector
  N -> (let V (absvector N) (do (zero-absvector-h V 0 N) V)))

(define zero-absvector-h
  _ I N -> ok where (>= I N)
  V I N -> (do (address-> V I 0) (zero-absvector-h V (+ I 1) N)))

(define next-gen
  Box -> (let G (+ (<-address Box 0) 1) (do (address-> Box 0 G) G)))

(define dfa-bfs
  _ _ _ _ _ _ _ _ _ _ _ Cur Count -> Count where (>= Cur Count)
  Nfa NumClasses ClassReps Unanchored? StopOnMatch Vis GenBox
  StateMap StatesVec TransRows AcceptVec Cur Count ->
    (let Key (<-address StatesVec Cur)
         FoundCur (hd Key)
         Active (tl (tl Key))
         Row (absvector NumClasses)
         _ (address-> TransRows Cur Row)
         NextCount (dfa-fill-row Nfa 0 NumClasses ClassReps Unanchored? StopOnMatch Vis GenBox
                                 StateMap StatesVec AcceptVec FoundCur Active Row Count)
      (if (= NextCount -1)
          -1
          (dfa-bfs Nfa NumClasses ClassReps Unanchored? StopOnMatch Vis GenBox
                   StateMap StatesVec TransRows AcceptVec (+ Cur 1) NextCount))))

(define dfa-fill-row
  _ Cls NumClasses _ _ _ _ _ _ _ _ _ _ _ Count -> Count where (>= Cls NumClasses)
  Nfa Cls NumClasses ClassReps Unanchored? StopOnMatch Vis GenBox
  StateMap StatesVec AcceptVec FoundCur Active Row Count ->
    (let Byte (<-address ClassReps Cls)
         Stepped (step-nfa-byte Nfa Active Byte)
         Seeds (if (and Unanchored? (not FoundCur))
                   (append Stepped [(nfa-prog.start Nfa)])
                   Stepped)
      (if (empty? Seeds)
          (do (address-> Row Cls (dfa-dead))
              (dfa-fill-row Nfa (+ Cls 1) NumClasses ClassReps Unanchored? StopOnMatch Vis GenBox
                            StateMap StatesVec AcceptVec FoundCur Active Row Count))
          (let Res (eps-close Nfa Seeds StopOnMatch Vis (next-gen GenBox))
               NextAcc (nth 1 Res)
               NextAct (nth 2 Res)
               NextFound (or FoundCur NextAcc)
            (if (and (not NextAcc) (empty? NextAct))
                (do (address-> Row Cls (dfa-dead))
                    (dfa-fill-row Nfa (+ Cls 1) NumClasses ClassReps Unanchored? StopOnMatch Vis GenBox
                                  StateMap StatesVec AcceptVec FoundCur Active Row Count))
                (let NextKey [NextFound NextAcc | NextAct]
                     Hit (shen-jit.dict-find StateMap NextKey)
                  (if (cons? Hit)
                      (do (address-> Row Cls (tl Hit))
                          (dfa-fill-row Nfa (+ Cls 1) NumClasses ClassReps Unanchored? StopOnMatch Vis GenBox
                                        StateMap StatesVec AcceptVec FoundCur Active Row Count))
                      (if (>= Count (max-dfa-states))
                          -1
                          (do (shen.dict-> StateMap NextKey Count)
                              (address-> StatesVec Count NextKey)
                              (address-> AcceptVec Count (if NextAcc 1 0))
                              (address-> Row Cls Count)
                              (dfa-fill-row Nfa (+ Cls 1) NumClasses ClassReps Unanchored? StopOnMatch Vis GenBox
                                            StateMap StatesVec AcceptVec FoundCur Active Row (+ Count 1)))))))))))

(define pack-dfa-table
  NumStates NumClasses ClassMap TransRows AcceptVec ->
    (let Trans (shen-jit.bytes (* (* NumStates NumClasses) 2))
         Accept (shen-jit.bytes NumStates)
         _ (pack-dfa-states 0 NumStates NumClasses TransRows AcceptVec Trans Accept)
      (:dfa-table
        start <- 0
        num-states <- NumStates
        num-classes <- NumClasses
        class-map <- ClassMap
        trans <- Trans
        accept <- Accept)))

\\ The states a search can be in past a match where it matches nothing, those that do not accept but
\\ follow one that does, which find-all keeps (find-all-past), a bit for each at each position: as
\\ [Table Width], Table holding the byte of a state's bit at 2S and its bit at 2S + 1, 0 for another,
\\ and Width the bytes a position takes. none where there are none, or more than 64, which would take
\\ more than 8 bytes a position.
(define past-table
  Dfa -> (let N (dfa-table.num-states Dfa)
              Seen (shen-jit.bytes N)
              _ (reach Dfa (accepting Dfa 0 []) Seen)
              Table (shen-jit.bytes (* 2 N))
              Count (number-past Dfa Seen Table 0 0)
           (if (or (= Count 0) (> Count 64))
               none
               [Table (shen-jit.shift-right (+ Count 7) 3)])))

(define accepting
  Dfa S Acc -> Acc where (>= S (dfa-table.num-states Dfa))
  Dfa S Acc -> (accepting Dfa (+ S 1) (if (= (shen-jit.u8 (dfa-table.accept Dfa) S) 1) [S | Acc] Acc)))

(define reach
  _ [] _ -> ok
  Dfa [S | Ss] Seen -> (reach Dfa Ss Seen) where (= (shen-jit.u8 Seen S) 1)
  Dfa [S | Ss] Seen -> (do (shen-jit.u8! Seen S 1) (reach Dfa (successors Dfa S 0 Ss) Seen)))

(define successors
  Dfa S C Acc -> Acc where (>= C (dfa-table.num-classes Dfa))
  Dfa S C Acc -> (let Next (shen-jit.u16 (dfa-table.trans Dfa) (* 2 (+ (* S (dfa-table.num-classes Dfa)) C)))
                   (successors Dfa S (+ C 1) (if (= Next 65535) Acc [Next | Acc]))))

(define number-past
  Dfa _ _ S Count -> Count where (>= S (dfa-table.num-states Dfa))
  Dfa Seen Table S Count ->
    (if (and (= (shen-jit.u8 Seen S) 1) (= (shen-jit.u8 (dfa-table.accept Dfa) S) 0))
        (do (shen-jit.u8! Table (* 2 S) (shen-jit.shift-right Count 3))
            (shen-jit.u8! Table (+ (* 2 S) 1) (shen-jit.shift-left 1 (shen-jit.bit-and Count 7)))
            (number-past Dfa Seen Table (+ S 1) (+ Count 1)))
        (number-past Dfa Seen Table (+ S 1) Count)))

(define pack-dfa-states
  S NumStates _ _ _ _ _ -> ok where (>= S NumStates)
  S NumStates NumClasses TransRows AcceptVec Trans Accept ->
    (do (shen-jit.u8! Accept S (<-address AcceptVec S))
        (pack-dfa-row (<-address TransRows S) 0 NumClasses (* (* S NumClasses) 2) Trans)
        (pack-dfa-states (+ S 1) NumStates NumClasses TransRows AcceptVec Trans Accept)))

(define pack-dfa-row
  _ C NumClasses _ _ -> ok where (>= C NumClasses)
  Row C NumClasses Base Trans ->
    (do (shen-jit.u16! Trans (+ Base (* C 2)) (<-address Row C))
        (pack-dfa-row Row (+ C 1) NumClasses Base Trans)))

)
