\\ PikeVM (Thompson NFA with captures and assertions), public API, and typed declarations.
\\ Part of module regex (lib/regex.shenmod).

(shen.x.namespace regex
  (use shen-jit)
  (use buffer)
  (use bytes)
  (use option)
  (shadow compile)
  (externals [none])
  (export t pattern regex? dfa? capture-count
          regex.compile => compile sre compile-pattern
          match? match-string? contains? contains-string?
          find find-from find-string find-all find-all-string
          captures captures-string
          split split-string replace-all replace-all-string)

\\ ---------------------------------------------------------------------------
\\ Compilation pipeline: IR -> outer anchor analysis -> NFA -> equivalence classes -> DFAs.

(define compile-ir
  IR ->
    (let Stripped (strip-outer-anchors IR)
         Body (nth 1 Stripped)
         AStart (nth 2 Stripped)
         AEnd (nth 3 Stripped)
         FullNfa (ir->nfa IR)
         BodyNfa (if (or AStart AEnd) (ir->nfa Body) FullNfa)
         Pf (extract-prefilter Body)
         PfKind (nth 1 Pf)
         PfByte (nth 2 Pf)
         PfClass (nth 3 Pf)
         NoAssert (not (nfa-prog.has-assert BodyNfa))
         Dfas (if NoAssert (build-all-dfas Body BodyNfa AStart AEnd) [none none none])
         MatchDfa (nth 1 Dfas)
         FindDfa (nth 2 Dfas)
         RevDfa (nth 3 Dfas)
         HasDfa (and (not (= MatchDfa none)) (not (= FindDfa none))
                     (or AStart AEnd (not (= RevDfa none))))
         Past (if (and HasDfa (not AStart) (not AEnd)) (past-table FindDfa) none)
      (:t anchored-start <- AStart
          anchored-end <- AEnd
          capture-count <- (nfa-prog.num-caps FullNfa)
          has-dfa <- HasDfa
          prefilter-kind <- PfKind
          prefilter-byte <- PfByte
          prefilter-class <- PfClass
          match-dfa <- (if HasDfa MatchDfa none)
          find-dfa <- (if HasDfa FindDfa none)
          rev-dfa <- (if HasDfa RevDfa none)
          body-nfa <- BodyNfa
          nfa <- FullNfa
          runs-past <- (or (not HasDfa) (not (= Past none)))
          past <- (if (= Past none) none (hd Past))
          past-width <- (if (= Past none) 0 (hd (tl Past))))))

(define build-all-dfas
  Body BodyNfa AStart AEnd ->
    (let ClsInfo (compute-byte-classes BodyNfa)
         NumCls (nth 1 ClsInfo)
         ClassMap (nth 2 ClsInfo)
         ClassReps (nth 3 ClsInfo)
         MatchDfa (build-dfa BodyNfa NumCls ClassMap ClassReps false false)
      (if (= MatchDfa none)
          [none none none]
          (cases (and AStart AEnd) [MatchDfa MatchDfa none]
                 AStart (let AnchDfa (build-dfa BodyNfa NumCls ClassMap ClassReps false true)
                          [MatchDfa AnchDfa none])
                 AEnd   (let RevNfa (ir->nfa (ir-reverse Body))
                             RevCls (compute-byte-classes RevNfa)
                             RevDfa (build-dfa RevNfa (nth 1 RevCls) (nth 2 RevCls) (nth 3 RevCls) false false)
                          [MatchDfa MatchDfa RevDfa])
                 true   (let FindDfa (build-dfa BodyNfa NumCls ClassMap ClassReps true true)
                          (if (= FindDfa none)
                              [none none none]
                              (let RevNfa (ir->nfa (ir-reverse Body))
                                   RevCls (compute-byte-classes RevNfa)
                                   RevDfa (build-dfa RevNfa (nth 1 RevCls) (nth 2 RevCls) (nth 3 RevCls) false false)
                                [MatchDfa FindDfa RevDfa])))))))

(define regex.compile
  Str -> (compile-ir (sre->ir (parse Str) false)))

(define sre
  Expr -> (compile-ir (sre->ir Expr false)))

(define compile-pattern
  Pat -> (compile-ir (sre->ir Pat false)))

(define regex?
  X -> (t? X))

(define dfa?
  R -> (t.has-dfa (check-regex R)))

(define capture-count
  R -> (t.capture-count (check-regex R)))

(define check-regex
  R -> (if (t? R) R (error "regex: ~S is not a compiled regex" R)))

\\ ---------------------------------------------------------------------------
\\ PikeVM: exact leftmost-first Thompson NFA simulation with assertions & captures.

(define at-word?
  Input Start End I ->
    (and (>= I Start) (< I End) (word-byte? (shen-jit.u8 Input I))))

(define check-assert
  1 _ Start _ Pos -> (= Pos Start)                                                      \\ bos
  2 _ _ End Pos -> (= Pos End)                                                          \\ eos
  3 Input Start _ Pos -> (or (= Pos Start) (= (shen-jit.u8 Input (- Pos 1)) 10))        \\ bol
  4 Input _ End Pos -> (or (= Pos End) (= (shen-jit.u8 Input Pos) 10))                  \\ eol
  5 Input Start End Pos -> (not (= (at-word? Input Start End (- Pos 1))                  \\ wb
                                   (at-word? Input Start End Pos)))
  6 Input Start End Pos -> (= (at-word? Input Start End (- Pos 1))                       \\ nwb
                              (at-word? Input Start End Pos))
  _ _ _ _ _ -> false)

(define make-slots
  NumCaps StartPos ->
    (let V (absvector (* NumCaps 2))
         _ (fill-slots-neg1 V 0 (* NumCaps 2))
         _ (address-> V 0 StartPos)
      V))

(define fill-slots-neg1
  _ I N -> ok where (>= I N)
  V I N -> (do (address-> V I -1) (fill-slots-neg1 V (+ I 1) N)))

(define clone-slots-set
  Slots N Idx Val ->
    (let Out (absvector N)
         _ (copy-absvector Out Slots 0 N)
         _ (address-> Out Idx Val)
      Out))

(define copy-absvector
  _ _ I N -> ok where (>= I N)
  Dst Src I N -> (do (address-> Dst I (<-address Src I)) (copy-absvector Dst Src (+ I 1) N)))

\\ Add thread [PC Slots] to NextList via epsilon-closure at Pos.
\\ Returns [Matched? BestSlots NextListRev].
(define pike-add
  _ S _ _ _ _ _ _ _ _ _ _ Best Next -> [false Best Next] where (< S 0)
  Nfa S Slots Input Start End Pos AnchEnd? WantCaps? NSlots Vis Gen Best Next ->
    (if (= (<-address Vis S) Gen)
        [false Best Next]
        (do (address-> Vis S Gen)
            (let Op (<-address (nfa-prog.ops Nfa) S)
              (pike-add-op Op Nfa S Slots Input Start End Pos AnchEnd? WantCaps? NSlots Vis Gen Best Next)))))

(define pike-add-op
  0 _ _ Slots _ _ End Pos AnchEnd? WantCaps? NSlots _ _ Best Next ->
    (if (or (not AnchEnd?) (= Pos End))
        (let Win (if WantCaps? (clone-slots-set Slots NSlots 1 Pos) [Slots Pos])
          [true Win Next])
        [false Best Next])
  1 _ S Slots _ _ _ _ _ _ _ _ _ Best Next -> [false Best [[S | Slots] | Next]]
  2 _ S Slots _ _ _ _ _ _ _ _ _ Best Next -> [false Best [[S | Slots] | Next]]
  3 Nfa S Slots Input Start End Pos AnchEnd? WantCaps? NSlots Vis Gen Best Next ->
    (let R1 (pike-add Nfa (<-address (nfa-prog.out1 Nfa) S) Slots
                      Input Start End Pos AnchEnd? WantCaps? NSlots Vis Gen Best Next)
      (if (nth 1 R1)
          R1
          (pike-add Nfa (<-address (nfa-prog.out2 Nfa) S) Slots
                    Input Start End Pos AnchEnd? WantCaps? NSlots Vis Gen (nth 2 R1) (nth 3 R1))))
  4 Nfa S Slots Input Start End Pos AnchEnd? WantCaps? NSlots Vis Gen Best Next ->
    (let NextSlots (if WantCaps?
                       (clone-slots-set Slots NSlots (<-address (nfa-prog.args Nfa) S) Pos)
                       Slots)
      (pike-add Nfa (<-address (nfa-prog.out1 Nfa) S) NextSlots
                Input Start End Pos AnchEnd? WantCaps? NSlots Vis Gen Best Next))
  5 Nfa S Slots Input Start End Pos AnchEnd? WantCaps? NSlots Vis Gen Best Next ->
    (if (check-assert (<-address (nfa-prog.args Nfa) S) Input Start End Pos)
        (pike-add Nfa (<-address (nfa-prog.out1 Nfa) S) Slots
                  Input Start End Pos AnchEnd? WantCaps? NSlots Vis Gen Best Next)
        [false Best Next])
  6 Nfa S Slots Input Start End Pos AnchEnd? WantCaps? NSlots Vis Gen Best Next ->
    (pike-add Nfa (<-address (nfa-prog.out1 Nfa) S) Slots
              Input Start End Pos AnchEnd? WantCaps? NSlots Vis Gen Best Next)
  _ _ _ _ _ _ _ _ _ _ _ _ _ Best Next -> [false Best Next])

(define pike-step-threads
  _ [] _ _ _ _ _ _ _ _ _ _ Best Next -> [false Best Next]
  Nfa [[S | Slots] | Rest] Byte Input Start End NextPos AnchEnd? WantCaps? NSlots Vis Gen Best Next ->
    (let Op (<-address (nfa-prog.ops Nfa) S)
         Arg (<-address (nfa-prog.args Nfa) S)
         Hit (if (= Op 1) (= Arg Byte) (bs-has? Arg Byte))
      (if Hit
          (let R (pike-add Nfa (<-address (nfa-prog.out1 Nfa) S) Slots
                           Input Start End NextPos AnchEnd? WantCaps? NSlots Vis Gen Best Next)
            (if (nth 1 R)
                R
                (pike-step-threads Nfa Rest Byte Input Start End NextPos
                                   AnchEnd? WantCaps? NSlots Vis Gen (nth 2 R) (nth 3 R))))
          (pike-step-threads Nfa Rest Byte Input Start End NextPos
                             AnchEnd? WantCaps? NSlots Vis Gen Best Next))))

\\ Run PikeVM over Input[Start..End) searching from SearchFrom.
\\ If WantCaps? is false, returns [MatchStart MatchEnd] or none.
\\ If WantCaps? is true, returns Slots absvector (2 * NumCaps) or none.
\\ M is find-all's memo (find-all-past), or none.
(define pike-run
  Nfa Input Start End SearchFrom AnchStart? AnchEnd? WantCaps? PfKind PfByte PfClass M ->
    (let NSlots (* (nfa-prog.num-caps Nfa) 2)
         Vis (make-zero-absvector (nfa-prog.num-states Nfa))
         GenBox (address-> (absvector 1) 0 1)
      (if (or AnchStart? (= PfKind 0))
          (pike-start Nfa Input Start End SearchFrom AnchStart? AnchEnd? WantCaps? NSlots
                      PfKind PfByte PfClass Vis GenBox M)
          (pike-jump Nfa Input Start End SearchFrom AnchStart? AnchEnd? WantCaps? NSlots
                     PfKind PfByte PfClass Vis GenBox M))))

\\ No thread is left and none has matched: a match can only start at a byte the prefilter
\\ accepts, so the search goes on from the next one at or after From.
(define pike-jump
  Nfa Input Start End From AnchStart? AnchEnd? WantCaps? NSlots PfKind PfByte PfClass Vis GenBox M ->
    (let Jump (if (= PfKind 1)
                  (bytes.find Input From End PfByte)
                  (bytes.span Input From End PfClass))
      (if (>= Jump End)
          none
          (pike-start Nfa Input Start End Jump AnchStart? AnchEnd? WantCaps? NSlots
                      PfKind PfByte PfClass Vis GenBox M))))

\\ Starts a thread at Pos, with no match yet, and runs from there.
(define pike-start
  Nfa Input Start End Pos AnchStart? AnchEnd? WantCaps? NSlots PfKind PfByte PfClass Vis GenBox M ->
    (let Slots (if WantCaps? (make-slots (nfa-prog.num-caps Nfa) Pos) Pos)
         R (pike-add Nfa (nfa-prog.start Nfa) Slots
                     Input Start End Pos AnchEnd? WantCaps? NSlots Vis (next-gen GenBox) none [])
      (pike-loop Nfa Input Start End Pos AnchStart? AnchEnd? WantCaps? NSlots
                 PfKind PfByte PfClass Vis GenBox (nth 2 R) (reverse (nth 3 R)) M)))

(define pike-loop
  _ _ _ End Pos _ _ _ _ _ _ _ _ _ Best _ _ -> Best where (>= Pos End)
  Nfa Input Start End Pos AnchStart? AnchEnd? WantCaps? NSlots
  PfKind PfByte PfClass Vis GenBox Best Cur M ->
    (cases (and (empty? Cur) (not (= Best none))) Best
           (and (empty? Cur) AnchStart?) none
           (and (empty? Cur) (not (= PfKind 0)))
             (pike-jump Nfa Input Start End (+ Pos 1) AnchStart? AnchEnd? WantCaps? NSlots
                        PfKind PfByte PfClass Vis GenBox M)
           (and (not (= M none)) (not (= Best none)) (pike-seen? M Best Cur Pos)) Best
           true
             (let Byte (shen-jit.u8 Input Pos)
                  NextPos (+ Pos 1)
                  Gen (next-gen GenBox)
                  R1 (pike-step-threads Nfa Cur Byte Input Start End NextPos
                                        AnchEnd? WantCaps? NSlots Vis Gen Best [])
                  Best1 (nth 2 R1)
                  Next1 (nth 3 R1)
                  Restart (and (= Best1 none) (not AnchStart?))
               (if (and Restart (empty? Next1) (not (= PfKind 0)))
                   (pike-jump Nfa Input Start End NextPos AnchStart? AnchEnd? WantCaps? NSlots
                              PfKind PfByte PfClass Vis GenBox M)
                   (let R2 (if Restart
                               (let Slots (if WantCaps? (make-slots (nfa-prog.num-caps Nfa) NextPos) NextPos)
                                 (pike-add Nfa (nfa-prog.start Nfa) Slots
                                           Input Start End NextPos AnchEnd? WantCaps? NSlots Vis Gen Best1 Next1))
                               R1)
                     (pike-loop Nfa Input Start End NextPos AnchStart? AnchEnd? WantCaps? NSlots
                                PfKind PfByte PfClass Vis GenBox (nth 2 R2) (reverse (nth 3 R2)) M))))))

\\ find-all's memo (find-all-past), of the threads' states, as dfa-past-loop keeps the DFA's: once a
\\ search has a match it starts no threads, and the states of those left, in order, are all that
\\ decides what follows. Kept where no thread matched at Pos, among those at Pos - lo in states, with
\\ Pos as where the search ended so far; true where they hold the same: nothing matches again.
(define pike-seen?
  M [_ End] Cur Pos ->
    (if (= End Pos)
        false
        (let Lo (memo.lo M)
             Bytes (memo.bytes M)
          (if (and (> Pos Lo) (<= Pos (memo.hi M)))
              (let Key (map (fn hd) Cur)
                   States (memo.states M)
                   Kept (<-address States (- Pos Lo))
                   Keys (if (cons? Kept) Kept [])
                (if (element? Key Keys)
                    (do (shen-jit.s32! Bytes 0 -1) true)
                    (do (shen-jit.s32! Bytes 0 Pos) (address-> States (- Pos Lo) [Key | Keys]) false)))
              (do (shen-jit.s32! Bytes 0 Pos) false)))))

\\ ---------------------------------------------------------------------------
\\ Core matching & search dispatch over (Input, Start, End, SearchFrom).

(define match-range?
  R Input Start End ->
    (if (t.has-dfa R)
        (dfa-match? (t.match-dfa R) Input Start End)
        (not (= (pike-run (t.nfa R) Input Start End Start true true false 0 0 "" none) none))))

(define find-range
  R Input Start End SearchFrom ->
    (if (> SearchFrom End)
        (option.none)
        (if (t.has-dfa R)
            (find-range-dfa R Input Start End SearchFrom)
            (let Res (pike-run (t.nfa R) Input Start End SearchFrom
                               (t.anchored-start R) (t.anchored-end R) false
                               (t.prefilter-kind R) (t.prefilter-byte R) (t.prefilter-class R) none)
              (if (= Res none) (option.none) (option.some (@p (nth 1 Res) (nth 2 Res))))))))

(define find-range-dfa
  R Input Start End SearchFrom ->
    (let AStart (t.anchored-start R)
         AEnd (t.anchored-end R)
      (cases (and AStart AEnd)
               (if (and (= SearchFrom Start) (dfa-match? (t.match-dfa R) Input Start End))
                   (option.some (@p Start End))
                   (option.none))
             AStart
               (if (not (= SearchFrom Start))
                   (option.none)
                   (let MEnd (dfa-find-anchored (t.find-dfa R) Input Start End)
                     (if (< MEnd 0) (option.none) (option.some (@p Start MEnd)))))
             AEnd
               \\ Trailing $ only: reverse DFA from End down to SearchFrom finds leftmost start!
               (let MStart (dfa-find-start (t.rev-dfa R) Input SearchFrom End)
                 (if (< MStart 0) (option.none) (option.some (@p MStart End))))
             true
               (let MEnd (dfa-find-end (t.find-dfa R) Input SearchFrom End
                                       (t.prefilter-kind R) (t.prefilter-byte R) (t.prefilter-class R))
                 (if (< MEnd 0)
                     (option.none)
                     (let MStart (dfa-find-start (t.rev-dfa R) Input SearchFrom MEnd)
                       (option.some (@p MStart MEnd))))))))

(define slots->captures
  Slots I N -> [] where (>= I N)
  Slots I N -> (let S (<-address Slots I)
                    E (<-address Slots (+ I 1))
                    Grp (if (or (< S 0) (< E 0)) (option.none) (option.some (@p S E)))
                 [Grp | (slots->captures Slots (+ I 2) N)]))

(define captures-range
  R Input Start End SearchFrom ->
    (if (t.has-dfa R)
        (let Span (find-range-dfa R Input Start End SearchFrom)
          (if (empty? Span)
              (option.none)
              (let Pair (hd Span)
                   MS (fst Pair)
                   ME (snd Pair)
                   Slots (pike-run (t.body-nfa R) Input MS ME MS true true true 0 0 "" none)
                (if (= Slots none)
                    (option.none)
                    (option.some (slots->captures Slots 0 (* (t.capture-count R) 2)))))))
        (let Slots (pike-run (t.nfa R) Input Start End SearchFrom
                             (t.anchored-start R) (t.anchored-end R) true
                             (t.prefilter-kind R) (t.prefilter-byte R) (t.prefilter-class R) none)
          (if (= Slots none)
              (option.none)
              (option.some (slots->captures Slots 0 (* (t.capture-count R) 2)))))))

(define find-all-range
  R Input Start End Limit ->
    (cases (< Limit 0) (error "regex: find-all limit ~S must be nonnegative" Limit)
           (t.runs-past R)
             (find-all-past R Input Start End Start Limit []
                            (:memo bytes <- (shen-jit.bytes 4) states <- none lo <- 0 hi <- 0 reached <- 0))
           true (find-all-loop R Input Start End Start Limit [])))

\\ A search reads on past its match while a longer one may come, to the end of the input where it never
\\ does, and the next starts again at the match's end: matches such as those of (?:a.*z|a) over
\\ "aaa...", one after another, took time quadratic in the input. What follows a state at a position
\\ does not depend on the search that came to it, so where a search can read on past its match
\\ (t.runs-past), find-all keeps in M the states searches had there, and one that comes to a position
\\ in a state kept there stops: no match follows. M grows to cover what a search reads more than 16
\\ bytes past its match, where an earlier search read on past that match too, keeping what it held
\\ from there (keep-past). Past their matches, searches read a position in a state once where M
\\ covers it, and a position at most twice where it does not yet, beside 16 bytes a match, so
\\ find-all takes time linear in the input, times the number of states that can follow a match.
(define find-all-past
  _ _ _ _ _ 0 Acc _ -> (reverse Acc)
  R Input Start End Pos Rem Acc M ->
    (if (> Pos End)
        (reverse Acc)
        (let Hit (find-range-past R Input Start End Pos M)
          (if (empty? Hit)
              (reverse Acc)
              (let Span (hd Hit)
                   S (fst Span)
                   E (snd Span)
                   _ (keep-past R M E)
                   NextPos (if (= S E) (+ E 1) E)
                (find-all-past R Input Start End NextPos (- Rem 1) [Span | Acc] M))))))

\\ find-range for find-all-past: unanchored, as runs-past is only there.
(define find-range-past
  R Input Start End SearchFrom M ->
    (cases (> SearchFrom End) (option.none)
           (t.has-dfa R)
             (let MEnd (dfa-find-past (t.find-dfa R) Input SearchFrom End
                                      (t.prefilter-kind R) (t.prefilter-byte R) (t.prefilter-class R)
                                      (memo.bytes M) (memo.lo M) (memo.hi M)
                                      (t.past R) (t.past-width R))
               (if (< MEnd 0)
                   (option.none)
                   (option.some (@p (dfa-find-start (t.rev-dfa R) Input SearchFrom MEnd) MEnd))))
           true
             (let Res (pike-run (t.nfa R) Input Start End SearchFrom
                                (t.anchored-start R) (t.anchored-end R) false
                                (t.prefilter-kind R) (t.prefilter-byte R) (t.prefilter-class R) M)
               (if (= Res none) (option.none) (option.some (@p (nth 1 Res) (nth 2 Res)))))))

\\ Grows M to cover E + 1 to where the last search ended, keeping what M has from E + 1 on, where
\\ that is more than 16 bytes past E and past what M covers, and an earlier search read on past E:
\\ where none did, as where each match reads on to the end of its line, no search would look.
(define keep-past
  R M E ->
    (let Ended (shen-jit.s32 (memo.bytes M) 0)
         Lo (memo.lo M)
         Hi (memo.hi M)
         Kept (if (> Hi E) (- Hi E) 0)
         Reached (memo.reached M)
         _ (if (> Ended Reached) (memo.reached-> M Ended) skip)
      (if (and (< E Reached) (> Ended (+ E 16)) (> Ended Hi))
          (do (if (t.has-dfa R)
                  (let W (t.past-width R)
                       Bytes (shen-jit.bytes (+ 4 (* W (+ (- Ended E) 1))))
                    (memo.bytes-> M (if (> Kept 0)
                                        (shen-jit.copy-bytes Bytes (+ 4 W) (memo.bytes M)
                                                             (+ 4 (* W (+ (- E Lo) 1))) (* W Kept))
                                        Bytes)))
                  (memo.states-> M (copy-kept (make-zero-absvector (+ (- Ended E) 1)) 1
                                              (memo.states M) (+ (- E Lo) 1) Kept)))
              (memo.lo-> M E)
              (memo.hi-> M Ended))
          skip)))

(define copy-kept
  To _ _ _ 0 -> To
  To I From J N -> (do (address-> To I (<-address From J)) (copy-kept To (+ I 1) From (+ J 1) (- N 1))))

(define find-all-loop
  _ _ _ _ _ 0 Acc -> (reverse Acc)
  R Input Start End Pos Rem Acc ->
    (if (> Pos End)
        (reverse Acc)
        (let Hit (find-range R Input Start End Pos)
          (if (empty? Hit)
              (reverse Acc)
              (let Span (hd Hit)
                   S (fst Span)
                   E (snd Span)
                   NextPos (if (= S E) (+ E 1) E)
                (find-all-loop R Input Start End NextPos (- Rem 1) [Span | Acc]))))))

\\ ---------------------------------------------------------------------------
\\ Public matching, search, capture, split, and replace APIs (view and string).

(define shift-span
  Base Pair -> (@p (- (fst Pair) Base) (- (snd Pair) Base)))

(define shift-opt-span
  Base Opt -> (if (empty? Opt) Opt (option.some (shift-span Base (hd Opt)))))

(define match?
  R View -> (let Rx (check-regex R)
                 V (buffer.check View)
              (match-range? Rx (buffer.view.owner V) (buffer.view.start V) (buffer.view.end V))))

(define match-string?
  R Str -> (let Rx (check-regex R)
                _ (if (string? Str) true (error "regex: expected string, got ~S" Str))
             (match-range? Rx Str 0 (shen-jit.bytes-length Str))))

(define contains?
  R View -> (cons? (find R View)))

(define contains-string?
  R Str -> (cons? (find-string R Str)))

(define find
  R View -> (find-from R View 0))

(define find-from
  R View Offset ->
    (let Rx (check-regex R)
         V (buffer.check View)
         Start (buffer.view.start V)
         End (buffer.view.end V)
         Len (- End Start)
         _ (if (and (shen-jit.fixnum? Offset) (>= Offset 0) (<= Offset Len))
               true
               (error "regex: offset ~S outside 0..~A" Offset Len))
      (shift-opt-span Start (find-range Rx (buffer.view.owner V) Start End (+ Start Offset)))))

(define find-string
  R Str -> (let Rx (check-regex R)
                _ (if (string? Str) true (error "regex: expected string, got ~S" Str))
             (find-range Rx Str 0 (shen-jit.bytes-length Str) 0)))

(define find-all
  R View Limit ->
    (let Rx (check-regex R)
         V (buffer.check View)
         Start (buffer.view.start V)
         End (buffer.view.end V)
      (map (/. P (shift-span Start P)) (find-all-range Rx (buffer.view.owner V) Start End Limit))))

(define find-all-string
  R Str Limit ->
    (let Rx (check-regex R)
         _ (if (string? Str) true (error "regex: expected string, got ~S" Str))
      (find-all-range Rx Str 0 (shen-jit.bytes-length Str) Limit)))

(define captures
  R View ->
    (let Rx (check-regex R)
         V (buffer.check View)
         Start (buffer.view.start V)
         End (buffer.view.end V)
         Res (captures-range Rx (buffer.view.owner V) Start End Start)
      (if (empty? Res)
          Res
          (option.some (map (/. G (shift-opt-span Start G)) (hd Res))))))

(define captures-string
  R Str ->
    (let Rx (check-regex R)
         _ (if (string? Str) true (error "regex: expected string, got ~S" Str))
      (captures-range Rx Str 0 (shen-jit.bytes-length Str) 0)))

(define split
  R View Limit ->
    (let V (buffer.check View)
         Len (buffer.length V)
         Matches (find-all R V Limit)
      (split-slices V 0 Len Matches)))

(define split-slices
  V Pos Len [] -> [(buffer.slice V Pos (- Len Pos))]
  V Pos Len [Span | Rest] ->
    [(buffer.slice V Pos (- (fst Span) Pos)) | (split-slices V (snd Span) Len Rest)])

(define split-string
  R Str Limit ->
    (let _ (if (string? Str) true (error "regex: expected string, got ~S" Str))
         Len (shen-jit.bytes-length Str)
         Matches (find-all-string R Str Limit)
      (split-str-slices Str 0 Len Matches)))

(define split-str-slices
  Str Pos Len [] -> [(shen-jit.bytes->string Str Pos (- Len Pos))]
  Str Pos Len [Span | Rest] ->
    [(shen-jit.bytes->string Str Pos (- (fst Span) Pos))
     | (split-str-slices Str (snd Span) Len Rest)])

(define replace-all
  R View Repl Limit ->
    (let V (buffer.check View)
         RV (buffer.check Repl)
         Len (buffer.length V)
         RLen (buffer.length RV)
         Matches (find-all R V Limit)
         OutCap (+ Len (* (length Matches) RLen))
         Bld (buffer.builder OutCap)
         _ (replace-build-view Bld V RV 0 Len Matches)
      (buffer.finish Bld)))

(define replace-build-view
  Bld V _ Pos Len [] -> (buffer.append! Bld (buffer.slice V Pos (- Len Pos)))
  Bld V RV Pos Len [Span | Rest] ->
    (do (buffer.append! Bld (buffer.slice V Pos (- (fst Span) Pos)))
        (buffer.append! Bld RV)
        (replace-build-view Bld V RV (snd Span) Len Rest)))

(define replace-all-string
  R Str Repl Limit ->
    (let _ (if (and (string? Str) (string? Repl)) true (error "regex: expected strings"))
         Len (shen-jit.bytes-length Str)
         RLen (shen-jit.bytes-length Repl)
         Matches (find-all-string R Str Limit)
         OutCap (+ Len (* (length Matches) RLen))
         Bld (buffer.builder OutCap)
         _ (replace-build-str Bld Str Repl RLen 0 Len Matches)
      (buffer.string (buffer.finish Bld))))

(define replace-build-str
  Bld Str _ _ Pos Len [] -> (buffer.append-string! Bld Str Pos Len)
  Bld Str Repl RLen Pos Len [Span | Rest] ->
    (do (buffer.append-string! Bld Str Pos (fst Span))
        (buffer.append-string! Bld Repl 0 RLen)
        (replace-build-str Bld Str Repl RLen (snd Span) Len Rest)))

\\ ---------------------------------------------------------------------------
\\ Typed declarations for (tc +) clients.

(declare regex.compile [string --> t])
(declare parse [string --> pattern])
(declare compile-pattern [pattern --> t])
(declare regex? [(protect A) --> boolean])
(declare dfa? [t --> boolean])
(declare capture-count [t --> fixnum])

(declare regex.lit [string --> pattern])
(declare byte [fixnum --> pattern])
(declare empty-pat [--> pattern])
(declare regex.any [--> pattern])
(declare regex.any-byte [--> pattern])
(declare regex.utf8-char [--> pattern])
(declare regex.bos [--> pattern])
(declare regex.eos [--> pattern])
(declare regex.bol [--> pattern])
(declare regex.eol [--> pattern])
(declare regex.wb [--> pattern])
(declare regex.nwb [--> pattern])
(declare regex.digit [--> pattern])
(declare regex.alpha [--> pattern])
(declare regex.alnum [--> pattern])
(declare regex.lower [--> pattern])
(declare regex.upper [--> pattern])
(declare regex.space [--> pattern])
(declare regex.blank [--> pattern])
(declare regex.xdigit [--> pattern])
(declare regex.word [--> pattern])
(declare regex.ascii [--> pattern])
(declare regex.print [--> pattern])
(declare regex.punct [--> pattern])
(declare regex.cntrl [--> pattern])
(declare regex.nonl [--> pattern])
(declare regex.seq [[list pattern] --> pattern])
(declare alt [[list pattern] --> pattern])
(declare star [pattern --> pattern])
(declare plus [pattern --> pattern])
(declare opt [pattern --> pattern])
(declare lazy-star [pattern --> pattern])
(declare lazy-plus [pattern --> pattern])
(declare lazy-opt [pattern --> pattern])
(declare repeat-pat [fixnum --> [fixnum --> [pattern --> pattern]]])
(declare lazy-repeat-pat [fixnum --> [fixnum --> [pattern --> pattern]]])
(declare regex.cap [pattern --> pattern])
(declare regex.nocase [pattern --> pattern])
(declare range-pat [fixnum --> [fixnum --> pattern]])
(declare byte-set [string --> pattern])
(declare not-byte-set [string --> pattern])

(declare match? [t --> [buffer.view --> boolean]])
(declare match-string? [t --> [string --> boolean]])
(declare contains? [t --> [buffer.view --> boolean]])
(declare contains-string? [t --> [string --> boolean]])
(declare find [t --> [buffer.view --> [option.t [fixnum * fixnum]]]])
(declare find-from [t --> [buffer.view --> [fixnum --> [option.t [fixnum * fixnum]]]]])
(declare find-string [t --> [string --> [option.t [fixnum * fixnum]]]])
(declare find-all [t --> [buffer.view --> [fixnum --> [list [fixnum * fixnum]]]]])
(declare find-all-string [t --> [string --> [fixnum --> [list [fixnum * fixnum]]]]])
(declare captures [t --> [buffer.view --> [option.t [list [option.t [fixnum * fixnum]]]]]])
(declare captures-string [t --> [string --> [option.t [list [option.t [fixnum * fixnum]]]]]])
(declare split [t --> [buffer.view --> [fixnum --> [list buffer.view]]]])
(declare split-string [t --> [string --> [fixnum --> [list string]]]])
(declare replace-all [t --> [buffer.view --> [buffer.view --> [fixnum --> buffer.view]]]])
(declare replace-all-string [t --> [string --> [string --> [fixnum --> string]]]])

)
