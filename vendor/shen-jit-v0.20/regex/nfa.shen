\\ Thompson NFA compiler, equivalence-class partitioner, prefilter extractor, and compiled structs.
\\ Part of module regex (lib/regex.shenmod).

(shen.x.namespace regex
  (use shen-jit)
  (use buffer)
  (use bytes)
  (import struct defstruct)
  (externals [bos eos bol eol wb nwb none pf-none pf-byte pf-class])

\\ ---------------------------------------------------------------------------
\\ Structs (typed fields so tc+ regex/run.shen reads DFA tables unboxed).

\\ Compiled immutable DFA tables over flat shen-jit.bytes.
\\ trans holds u16 next-state IDs (65535 = dead) at ((State * NumClasses) + Class) * 2.
\\ accept holds u8 (0 or 1) per state.
(defstruct dfa-table
  (start : fixnum)
  (num-states : fixnum)
  (num-classes : fixnum)
  (class-map : buffer.storage)
  (trans : buffer.storage)
  (accept : buffer.storage))

\\ Compiled Thompson NFA (0-based state indices in parallel vectors).
\\ ops: 0=match, 1=byte, 2=class, 3=split, 4=save, 5=assert, 6=jmp.
(defstruct nfa-prog
  start
  num-states
  num-caps
  has-assert
  ops
  args
  out1
  out2)

\\ Compiled immutable regex object (public type regex.t).
\\ prefilter-kind: 0=none, 1=byte (prefilter-byte), 2=class (prefilter-class is 96-byte bytes.class-not).
(defstruct t
  anchored-start
  anchored-end
  capture-count
  has-dfa
  prefilter-kind
  prefilter-byte
  prefilter-class
  match-dfa
  find-dfa
  rev-dfa
  body-nfa
  nfa
  runs-past
  past
  past-width)

\\ What find-all keeps between its searches where they can read on past a match (find-all-past): where
\\ the last ended, as an s32 at 0 of bytes, -1 where it stopped at a state kept; the furthest any
\\ ended, as reached; and the states its
\\ searches had past their matches at each position from lo + 1 to hi: for the DFA, the bits of
\\ past-table, past-width bytes from 4 + past-width (Pos - lo) in bytes; for the PikeVM, a list of
\\ thread lists at Pos - lo in states.
(defstruct memo
  (mutable bytes)
  (mutable states)
  (mutable lo)
  (mutable hi)
  (mutable reached))

\\ ---------------------------------------------------------------------------
\\ Outer anchor stripping: ^[...]$ without internal assertions can run in the DFA.

(define strip-outer-anchors
  [ir-assert bos] -> [[ir-empty] true false]
  [ir-assert eos] -> [[ir-empty] false true]
  [ir-seq Ps] -> (let R1 (strip-leading-bos Ps false)
                      Mid (nth 1 R1)
                      AStart (nth 2 R1)
                      R2 (strip-trailing-eos (reverse Mid) false)
                      Body (reverse (nth 1 R2))
                      AEnd (nth 2 R2)
                   [(norm-seq Body) AStart AEnd])
  P -> [P false false])

(define strip-leading-bos
  [[ir-assert bos] | Rest] _ -> (strip-leading-bos Rest true)
  Ps Flag -> [Ps Flag])

(define strip-trailing-eos
  [[ir-assert eos] | Rest] _ -> (strip-trailing-eos Rest true)
  Ps Flag -> [Ps Flag])

\\ ---------------------------------------------------------------------------
\\ Reverse IR (for reverse greedy DFA finding MatchStart from MatchEnd).

(define ir-reverse
  [ir-seq Ps] -> [ir-seq (map (fn ir-reverse) (reverse Ps))]
  [ir-or Ps] -> [ir-or (map (fn ir-reverse) Ps)]
  [ir-rep Min Max G P] -> [ir-rep Min Max G (ir-reverse P)]
  [ir-cap P] -> (ir-reverse P)
  P -> P)

\\ ---------------------------------------------------------------------------
\\ Prefilter extraction (leading required byte or byte class for bytes.find / bytes.span).

(define first-set
  [ir-empty] -> [true (bs-empty)]
  [ir-fail] -> [false (bs-empty)]
  [ir-byte B] -> [false (bs-single-byte B)]
  [ir-class Bs] -> [false (bs-copy Bs)]
  [ir-assert _] -> [true (bs-empty)]
  [ir-cap P] -> (first-set P)
  [ir-seq Ps] -> (first-set-seq Ps (bs-empty))
  [ir-or Ps] -> (first-set-or Ps false (bs-empty))
  [ir-rep Min _ _ P] -> (let R (first-set P)
                          [(if (= Min 0) true (nth 1 R)) (nth 2 R)]))

(define first-set-seq
  [] Acc -> [true Acc]
  [P | Rest] Acc -> (let R (first-set P)
                         Acc2 (bs-union! Acc (nth 2 R))
                      (if (nth 1 R)
                          (first-set-seq Rest Acc2)
                          [false Acc2])))

(define first-set-or
  [] Null Acc -> [Null Acc]
  [P | Rest] Null Acc -> (let R (first-set P)
                           (first-set-or Rest (or Null (nth 1 R)) (bs-union! Acc (nth 2 R)))))

\\ Returns [Kind Byte ClassNot96]: Kind 0=none, 1=byte, 2=class.
(define extract-prefilter
  IR -> (let R (first-set IR)
             Null (nth 1 R)
             Bs (nth 2 R)
          (if Null
              [0 0 ""]
              (let Single (bs-single Bs)
                (cases (= Single -1) [0 0 ""]
                       (>= Single 0) [1 Single ""]
                       true (if (< (bs-count Bs) 256)
                                [2 0 (bytes.class-not (bs->bytes-class Bs))]
                                [0 0 ""]))))))

\\ ---------------------------------------------------------------------------
\\ Thompson NFA builder (bounded to 4096 states to prevent compile-time blowup).

(define max-nfa-states -> 4096)

(define assert-code
  bos -> 1
  eos -> 2
  bol -> 3
  eol -> 4
  wb  -> 5
  nwb -> 6)

\\ Builder state: [Count CapCount HasAssert Ops Args Out1 Out2] (accumulated in reverse lists).
(define b-add
  B Op Arg O1 O2 ->
    (let N (nth 1 B)
         _ (if (>= N (max-nfa-states)) (error "regex: pattern too large (exceeds ~A NFA states)" (max-nfa-states)) true)
      [(+ N 1) (nth 2 B) (or (nth 3 B) (= Op 5))
       [Op | (nth 4 B)] [Arg | (nth 5 B)] [O1 | (nth 6 B)] [O2 | (nth 7 B)]]))

(define b-next-id
  B -> (nth 1 B))

\\ Number [ir-cap P] nodes in strict left-to-right preorder starting at 1, producing [ir-cap Idx P].
\\ Doing this before Thompson expansion ensures seq emits groups in source order and repeated
\\ groups like ([a-z])+ share a single capture slot across all unrolled copies.
(define number-caps
  IR -> (number-caps-h IR 1))

(define number-caps-h
  [ir-cap P] Next -> (let R (number-caps-h P (+ Next 1))
                       [[ir-cap Next (nth 1 R)] (nth 2 R)])
  [ir-seq Ps] Next -> (let R (number-caps-list Ps Next [])
                        [[ir-seq (nth 1 R)] (nth 2 R)])
  [ir-or Ps] Next -> (let R (number-caps-list Ps Next [])
                       [[ir-or (nth 1 R)] (nth 2 R)])
  [ir-rep Min Max G P] Next -> (let R (number-caps-h P Next)
                                 [[ir-rep Min Max G (nth 1 R)] (nth 2 R)])
  P Next -> [P Next])

(define number-caps-list
  [] Next Acc -> [(reverse Acc) Next]
  [P | Rest] Next Acc -> (let R (number-caps-h P Next)
                           (number-caps-list Rest (nth 2 R) [(nth 1 R) | Acc])))

\\ Emit IR fragment jumping to Target state; returns [EntryId Builder].
(define emit-ir
  [ir-empty] Target B -> [Target B]
  [ir-fail] _ B -> (let Id (b-next-id B)
                        B1 (b-add B 2 (bs-empty) -1 -1)
                     [Id B1])
  [ir-byte Byte] Target B -> (let Id (b-next-id B)
                                  B1 (b-add B 1 Byte Target -1)
                               [Id B1])
  [ir-class Bs] Target B -> (let Id (b-next-id B)
                                 B1 (b-add B 2 Bs Target -1)
                              [Id B1])
  [ir-assert Kind] Target B -> (let Id (b-next-id B)
                                    B1 (b-add B 5 (assert-code Kind) Target -1)
                                 [Id B1])
  [ir-seq Ps] Target B -> (emit-seq (reverse Ps) Target B)
  [ir-or Ps] Target B -> (emit-or Ps Target B)
  [ir-cap CapIdx P] Target B ->
    (let CloseId (b-next-id B)
         B1 (b-add B 4 (+ (* CapIdx 2) 1) Target -1)
         R (emit-ir P CloseId B1)
         BodyId (nth 1 R)
         B2 (nth 2 R)
         OpenId (b-next-id B2)
         B3 (b-add B2 4 (* CapIdx 2) BodyId -1)
      [OpenId B3])
  [ir-rep Min Max Greedy P] Target B -> (emit-rep Min Max Greedy P Target B))

(define emit-seq
  [] Target B -> [Target B]
  [P | Rest] Target B -> (let R (emit-ir P Target B)
                           (emit-seq Rest (nth 1 R) (nth 2 R))))

(define emit-or
  [] _ B -> (emit-ir [ir-fail] -1 B)
  [P] Target B -> (emit-ir P Target B)
  [P | Rest] Target B ->
    (let R1 (emit-ir P Target B)
         Id1 (nth 1 R1)
         B1 (nth 2 R1)
         R2 (emit-or Rest Target B1)
         Id2 (nth 1 R2)
         B2 (nth 2 R2)
         SplitId (b-next-id B2)
         B3 (b-add B2 3 0 Id1 Id2)
      [SplitId B3]))

(define emit-rep
  Min none Greedy P Target B ->
    (let RStar (emit-star Greedy P Target B)
      (emit-fixed-copies Min P (nth 1 RStar) (nth 2 RStar)))
  Min Max Greedy P Target B ->
    (let ROpt (emit-opt-copies (- Max Min) Greedy P Target B)
      (emit-fixed-copies Min P (nth 1 ROpt) (nth 2 ROpt))))

(define emit-fixed-copies
  0 _ Target B -> [Target B]
  N P Target B -> (let R (emit-ir P Target B)
                    (emit-fixed-copies (- N 1) P (nth 1 R) (nth 2 R))))

(define emit-opt-copies
  0 _ _ Target B -> [Target B]
  N Greedy P Target B ->
    (let RNext (emit-opt-copies (- N 1) Greedy P Target B)
         NextId (nth 1 RNext)
         B1 (nth 2 RNext)
         RBody (emit-ir P NextId B1)
         BodyId (nth 1 RBody)
         B2 (nth 2 RBody)
         SplitId (b-next-id B2)
         B3 (if Greedy
                (b-add B2 3 0 BodyId Target)
                (b-add B2 3 0 Target BodyId))
      [SplitId B3]))

\\ Emit P* jumping to Target: allocate a placeholder split node, emit P jumping back to it,
\\ then patch the split node's branches after vectors are materialized (using a backpatch list).
\\ Simpler: emit a JMP placeholder node that points to -2, or emit Split first with Out1 = -999
\\ and patch it via a small patch table! Here we patch in the vector materialization step.
(define emit-star
  Greedy P Target B ->
    (let SplitId (b-next-id B)
         \\ Placeholder split: Arg holds [patch-split Greedy Target] so materialize patches Out1/Out2.
         B1 (b-add B 3 [patch-split Greedy Target] -1 -1)
         RBody (emit-ir P SplitId B1)
         BodyId (nth 1 RBody)
         B2 (nth 2 RBody)
         \\ Record patch by emitting a marker? Even cleaner: store BodyId in a patch list!
         \\ Actually, since build-nfa converts lists to vectors once at the end, we can use
         \\ a lightweight patch list in Builder! Let's handle patch-split via a clean helper.
         B3 (patch-split-builder B2 SplitId Greedy BodyId Target)
      [SplitId B3]))

(define patch-split-builder
  B SplitId Greedy BodyId Target ->
    (let N (nth 1 B)
         O1 (if Greedy BodyId Target)
         O2 (if Greedy Target BodyId)
         RevIdx (- (- N 1) SplitId)
      [N (nth 2 B) (nth 3 B)
       (nth 4 B)
       (replace-nth (nth 5 B) RevIdx 0)
       (replace-nth (nth 6 B) RevIdx O1)
       (replace-nth (nth 7 B) RevIdx O2)]))

(define replace-nth
  [_ | Rest] 0 Val -> [Val | Rest]
  [X | Rest] I Val -> [X | (replace-nth Rest (- I 1) Val)])

(define list->vec0
  Xs -> (let N (length Xs)
             V (absvector N)
          (do (fill-vec0 V 0 Xs) V)))

(define fill-vec0
  _ _ [] -> ok
  V I [X | Xs] -> (do (address-> V I X) (fill-vec0 V (+ I 1) Xs)))

(define ir->nfa
  IR ->
    (let Num (number-caps IR)
         NumIR (nth 1 Num)
         TotalCaps (nth 2 Num)
         B0 [0 TotalCaps false [] [] [] []]
         MatchId 0
         B1 (b-add B0 0 0 -1 -1) \\ state 0 is always OP_MATCH
         R (emit-ir NumIR MatchId B1)
         StartId (nth 1 R)
         BF (nth 2 R)
         N (nth 1 BF)
      (:nfa-prog
        start <- StartId
        num-states <- N
        num-caps <- TotalCaps
        has-assert <- (nth 3 BF)
        ops <- (list->vec0 (reverse (nth 4 BF)))
        args <- (list->vec0 (reverse (nth 5 BF)))
        out1 <- (list->vec0 (reverse (nth 6 BF)))
        out2 <- (list->vec0 (reverse (nth 7 BF))))))

\\ ---------------------------------------------------------------------------
\\ Byte equivalence-class partitioner (256 bytes -> K classes).
\\ Splits 0..255 by membership in every byte/class state of the NFA.

(define collect-predicates
  Nfa I N Acc -> (reverse Acc) where (>= I N)
  Nfa I N Acc ->
    (let Op (<-address (nfa-prog.ops Nfa) I)
         Arg (<-address (nfa-prog.args Nfa) I)
      (cases (= Op 1) (collect-predicates Nfa (+ I 1) N [(bs-single-byte Arg) | Acc])
             (= Op 2) (collect-predicates Nfa (+ I 1) N [Arg | Acc])
             true     (collect-predicates Nfa (+ I 1) N Acc))))

\\ Deduplicate bitsets so byte signatures stay small.
(define dedup-bitsets
  [] Acc -> (reverse Acc)
  [B | Rest] Acc -> (if (bs-member? B Acc)
                        (dedup-bitsets Rest Acc)
                        (dedup-bitsets Rest [B | Acc])))

(define bs-member?
  _ [] -> false
  B [X | Xs] -> (if (bs-equal? B X) true (bs-member? B Xs)))

(define byte-signature
  _ [] -> []
  Byte [Bs | Rest] -> [(if (bs-has? Bs Byte) 1 0) | (byte-signature Byte Rest)])

\\ Returns [NumClasses ClassMap256 ClassRepVec].
(define compute-byte-classes
  Nfa ->
    (let Preds (dedup-bitsets (collect-predicates Nfa 0 (nfa-prog.num-states Nfa) []) [])
         ClassMap (shen-jit.bytes 256)
         Seen (shen.dict 64)
         R (assign-classes 0 Preds ClassMap Seen 0 [])
         NumCls (nth 1 R)
         Reps (list->vec0 (reverse (nth 2 R)))
      [NumCls ClassMap Reps]))

(define assign-classes
  256 _ _ _ NextId Reps -> [NextId Reps]
  Byte Preds ClassMap Seen NextId Reps ->
    (let Sig (byte-signature Byte Preds)
         Hit (shen-jit.dict-find Seen Sig)
      (if (cons? Hit)
          (do (shen-jit.u8! ClassMap Byte (tl Hit))
              (assign-classes (+ Byte 1) Preds ClassMap Seen NextId Reps))
          (do (shen.dict-> Seen Sig NextId)
              (shen-jit.u8! ClassMap Byte NextId)
              (assign-classes (+ Byte 1) Preds ClassMap Seen (+ NextId 1) [Byte | Reps])))))

)
