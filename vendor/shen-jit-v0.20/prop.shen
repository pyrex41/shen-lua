\\ Property-based testing with deterministic seeds, runtime edge-value biasing, and integrated
\\ choice-stream shrinking: module prop.
\\
\\ A generator (prop.gen A) is a function taking an internal choice stream and returning a value A.
\\ During generation, draws come from SplitMix64 (over lib/word.shen) and are recorded as a sequence
\\ of non-negative fixnums. When a property fails or raises an error, the shrinker reduces that choice
\\ sequence directly (deleting chunks, zeroing chunks, and binary-searching individual draws toward 0)
\\ and replays the generator, so map, bind, tuple, list, and such-that shrink automatically.
\\
\\   (prop.check "addition commutes" 200
\\     (prop.tuple [(prop.fixnum) (prop.fixnum)])
\\     (/. Xs (let A (hd Xs) B (hd (tl Xs))
\\              (trap-error (= (+ A B) (+ B A)) (/. _ true)))))

(shen.x.namespace prop
  (use shen-jit)
  (use word)
  (use buffer)
  (use option)
  (import struct defstruct)
  (externals [draw replay none prop-discard prop-overrun])
  (export
    \\ Outcome types, predicates, and accessors
    result gen choices passed passed? failed failed?
    name trials seed trial original shrunk error-text format
    \\ Runners and sampling
    check check-seed sample
    \\ Primitive and edge-biased generators
    prop.bool => bool
    prop.fixnum => fixnum
    prop.fixnum-range => fixnum-range
    prop.float => float
    prop.finite-float => finite-float
    prop.byte => byte
    prop.bytes => bytes
    prop.view => view
    prop.string => string
    prop.ascii => ascii
    prop.symbol => symbol
    \\ Combinators
    constant one-of frequency
    prop.map => map
    prop.bind => bind
    such-that
    prop.pair => pair
    prop.tuple => tuple
    prop.list => list
    prop.list-of-length => list-of-length
    prop.vector => vector
    prop.option => option
    \\ Low-level choice primitive for custom generators
    draw-nat)

\\ ---------------------------------------------------------------------------
\\ Outcome structs and SplitMix64 PRNG (over lib/word.shen).

(defstruct passed name trials seed)
(defstruct failed name seed trial original shrunk error)

(define name
  R -> (passed.name R) where (passed? R)
  R -> (failed.name R) where (failed? R)
  R -> (error "prop: ~S is not a property result" R))

(define trials
  R -> (passed.trials R) where (passed? R)
  R -> (failed.trial R) where (failed? R)
  R -> (error "prop: ~S is not a property result" R))

(define seed
  R -> (passed.seed R) where (passed? R)
  R -> (failed.seed R) where (failed? R)
  R -> (error "prop: ~S is not a property result" R))

(define trial
  R -> (failed.trial R) where (failed? R)
  R -> (error "prop: ~S did not fail" R))

(define original
  R -> (failed.original R) where (failed? R)
  R -> (error "prop: ~S did not fail" R))

(define shrunk
  R -> (failed.shrunk R) where (failed? R)
  R -> (error "prop: ~S did not fail" R))

(define error-text
  R -> (failed.error R) where (failed? R)
  R -> (error "prop: ~S did not fail" R))

(define format
  R -> (make-string "PASS ~A (~A trials, seed ~A)" (passed.name R) (passed.trials R) (passed.seed R))
      where (passed? R)
  R -> (let Err (failed.error R)
         (if (= Err "")
             (make-string "FAIL ~A (seed ~A, trial ~A): shrunk ~R (original ~R)"
                          (failed.name R) (failed.seed R) (failed.trial R) (failed.shrunk R) (failed.original R))
             (make-string "FAIL ~A (seed ~A, trial ~A): error ~S on shrunk ~R (original ~R)"
                          (failed.name R) (failed.seed R) (failed.trial R) Err (failed.shrunk R) (failed.original R))))
      where (failed? R)
  R -> (error "prop: ~S is not a property result" R))

(define sm-gamma -> (word.of-halves 2654435769 2135587861)) \\ 0x9e3779b97f4a7c15
(define sm-mul1  -> (word.of-halves 3210233709 484763065))  \\ 0xbf58476d1ce4e5b9
(define sm-mul2  -> (word.of-halves 2496678331 321982955))  \\ 0x94d049bb133111eb

\\ Mutable PRNG state holding one boxed word.t in a 1-slot absvector.
(define rng-new
  Seed -> (let R (absvector 1)
               _ (address-> R 0 (word.of Seed))
            R))

(define rng-next-word
  R -> (let S (word.+ (<-address R 0) (sm-gamma))
            _ (address-> R 0 S)
            Z1 (word.* (word.bit-xor S (word.shr S 30)) (sm-mul1))
            Z2 (word.* (word.bit-xor Z1 (word.shr Z1 27)) (sm-mul2))
         (word.bit-xor Z2 (word.shr Z2 31))))

\\ Draw a non-negative fixnum in 0..Limit inclusive from R.
\\ Mask off top 3 bits of the 64-bit word so the value is always a non-negative 61-bit fixnum (0..2^61-1).
(define rng-nat
  _ 0 -> 0
  R Limit -> (let W (word.shr (rng-next-word R) 3)
                  N (word.to-fixnum W)
               (if (= Limit 2305843009213693951)
                   N
                   (shen-jit.remainder N (+ Limit 1)))))

\\ ---------------------------------------------------------------------------
\\ Choice stream: records draws during generation and replays/clamps them during shrinking.

(defstruct cstream
  mode
  (mutable choices)
  (mutable pos)
  len
  max-choices
  rng)

(define draw-stream
  Rng Max -> (:cstream mode <- draw choices <- [] pos <- 0 len <- 0 max-choices <- Max rng <- Rng))

(define replay-stream
  Vec Len -> (:cstream mode <- replay choices <- Vec pos <- 0 len <- Len max-choices <- Len rng <- none))

(define raise-discard -> (simple-error "prop:discard"))
(define raise-overrun -> (simple-error "prop:overrun"))

\\ The most draws one value may take: past it, a run raises, rather than leave large values out.
(define max-draws -> 65536)

(define overrun
  Name -> (error "prop: ~A: a value took more than ~A draws; bound its generator" Name (max-draws)))

\\ Draw an integer in 0..Limit (inclusive, Limit >= 0) from S.
(define draw-nat
  S Limit -> (do (if (and (shen-jit.fixnum? Limit) (>= Limit 0))
                     true
                     (error "prop: draw-nat limit ~S must be a non-negative fixnum" Limit))
                 (if (= (cstream.mode S) draw)
                     (let P (cstream.pos S)
                          _ (if (< P (cstream.max-choices S)) true (raise-overrun))
                          V (rng-nat (cstream.rng S) Limit)
                          _ (cstream.choices-> S [V | (cstream.choices S)])
                          _ (cstream.pos-> S (+ P 1))
                       V)
                     (let P (cstream.pos S)
                          L (cstream.len S)
                       (if (>= P L)
                           0
                           (let V (<-address (cstream.choices S) P)
                                _ (cstream.pos-> S (+ P 1))
                             (if (> V Limit) Limit V)))))))

\\ Convert recorded reversed choice list into a 0-indexed absvector of length N.
(define choices-vector
  RevList N -> (let V (absvector N)
                 (fill-rev V RevList (- N 1))))

(define fill-rev
  V [] _ -> V
  V [X | Xs] I -> (do (address-> V I X) (fill-rev V Xs (- I 1))))

\\ ---------------------------------------------------------------------------
\\ Runtime constants and edge tables.

(define edge-fixnums
  -> [0 1 -1 2 -2 7 8 15 16 127 128 255 256 32767 65535
      2147483647 -2147483648 4294967295
      2305843009213693950 2305843009213693951 (- -2305843009213693951 1)])

(define edge-bytes
  -> [0 1 2 10 13 32 34 47 92 127 128 254 255])

(define edge-lengths
  -> [0 1 2 3 4 7 8 9 15 16 17 31 32 33 64])

\\ The reader gives the integer 2 for 2.0, so each edge is made a float, and -0.0 is -1 times 0.0.
(define edge-floats
  -> (let Inf (+ 1e308 1e308)
       (append (edge-finite-floats) [Inf (- 0 Inf) (- Inf Inf)])))

(define edge-finite-floats
  -> (let Zero (shen-jit.float 0)
       [Zero (* -1 Zero) | (map (fn shen-jit.float) [1 -1 0.5 -0.5 2 -2 1e-308 -1e-308 1e308 -1e308
                                                     9007199254740992 -9007199254740992])]))

\\ ---------------------------------------------------------------------------
\\ Primitive and edge-biased generators.

(define prop.bool
  -> (/. S (= (draw-nat S 1) 1)))

(define prop.byte
  -> (let Edges (edge-bytes)
          NE (- (length Edges) 1)
       (/. S (let Tag (draw-nat S 7)
               (cases (= Tag 0) (draw-nat S 127)
                      (= Tag 1) (nth (+ (draw-nat S NE) 1) Edges)
                      true (draw-nat S 255))))))

\\ Full signed 62-bit fixnum generator biased toward small values, powers of two, and MIN/MAX_FIXNUM.
\\ Choice 0 -> 0, so shrinking moves directly toward 0.
(define prop.fixnum
  -> (let Edges (edge-fixnums)
          NE (- (length Edges) 1)
       (/. S (let Tag (draw-nat S 4)
               (cases (= Tag 0) (draw-nat S 100)
                      (= Tag 1) (- 0 (+ (draw-nat S 100) 1))
                      (= Tag 2) (nth (+ (draw-nat S NE) 1) Edges)
                      true (let Bits (draw-nat S 61)
                                Sign (draw-nat S 1)
                                Mag (cases (= Bits 0) 0
                                           (= Bits 61) (draw-nat S 2305843009213693951)
                                           true (draw-nat S (- (shen-jit.shift-left 1 Bits) 1)))
                             (if (= Sign 0) Mag (- (- 0 Mag) 1))))))))

\\ Uniform-ish fixnum in Lo..Hi inclusive, handling spans > MAX_FIXNUM cleanly via 64-bit word math
\\ and biasing 0 (when in range) and endpoints Lo, Hi.
(define prop.fixnum-range
  Lo Hi ->
    (do (if (and (shen-jit.fixnum? Lo) (shen-jit.fixnum? Hi) (<= Lo Hi))
            true
            (error "prop: invalid fixnum range ~S..~S" Lo Hi))
        (if (= Lo Hi)
            (/. S Lo)
            (let HasZero (and (<= Lo 0) (<= 0 Hi))
                 Base (if HasZero 0 Lo)
                 SpanW (word.- (word.of Hi) (word.of Lo))
                 Small (word.u<= SpanW (word.of 2305843009213693951))
                 SpanN (if Small (word.to-fixnum SpanW) 0)
              (/. S (let Tag (draw-nat S 7)
                      (cases (= Tag 0) Base
                             (= Tag 7) (let Pick (draw-nat S 3)
                                         (cases (= Pick 0) Base
                                                (= Pick 1) Lo
                                                (= Pick 2) Hi
                                                true (if (< Lo Hi) (+ Lo 1) Lo)))
                             true (if Small
                                      (let Off (draw-nat S SpanN)
                                        (word.to-fixnum (word.+ (word.of Lo) (word.of Off))))
                                      (draw-wide-range S Lo Hi SpanW)))))))))

\\ Draw in Lo..Hi when Hi - Lo > 2^61 - 1 (up to 2^62 - 1) using two 31-bit draws.
(define draw-wide-range
  S Lo Hi SpanW ->
    (let HiBits (draw-nat S 2147483647)
         LoBits (draw-nat S 2147483647)
         W62 (word.bit-or (word.shl (word.of HiBits) 31) (word.of LoBits))
      (if (word.u<= W62 SpanW)
          (word.to-fixnum (word.+ (word.of Lo) W62))
          (let Half (word.shr SpanW 1)
            (if (= (draw-nat S 1) 0)
                (word.to-fixnum (word.+ (word.of Lo) (word.bit-and W62 Half)))
                (word.to-fixnum (word.- (word.of Hi) (word.bit-and W62 Half))))))))

(define gen-float-from
  Edges ->
    (let NE (- (length Edges) 1)
      (/. S (let Tag (draw-nat S 7)
              (cases (= Tag 0) (shen-jit.float (draw-nat S 100))
                     (= Tag 1) (nth (+ (draw-nat S NE) 1) Edges)
                     true (let Sign (if (= (draw-nat S 1) 0) 1.0 -1.0)
                               Whole (shen-jit.float (draw-nat S 10000))
                               Frac (/ (shen-jit.float (draw-nat S 10000)) 10000.0)
                            (* Sign (+ Whole Frac))))))))

(define prop.float -> (gen-float-from (edge-floats)))
(define prop.finite-float -> (gen-float-from (edge-finite-floats)))

\\ Length helper biased toward 0 and boundary lengths, capped at MaxLen.
(define draw-length
  S MaxLen ->
    (do (if (and (shen-jit.fixnum? MaxLen) (>= MaxLen 0))
            true
            (error "prop: max length ~S must be a non-negative fixnum" MaxLen))
        (if (= MaxLen 0)
            0
            (let Tag (draw-nat S 5)
              (cases (= Tag 0) (draw-nat S (if (< MaxLen 8) MaxLen 8))
                     (= Tag 1) (let Edges (edge-lengths)
                                    Raw (nth (+ (draw-nat S (- (length Edges) 1)) 1) Edges)
                                 (if (> Raw MaxLen) MaxLen Raw))
                     true (draw-nat S MaxLen))))))

(define fill-bytes-gen
  B _ I N _ -> B where (= I N)
  B S I N ByteGen -> (do (shen-jit.u8! B I (ByteGen S)) (fill-bytes-gen B S (+ I 1) N ByteGen)))

(define prop.bytes
  MaxLen ->
    (let ByteGen (prop.byte)
      (/. S (let N (draw-length S MaxLen)
                 B (shen-jit.bytes N)
              (fill-bytes-gen B S 0 N ByteGen)))))

\\ Buffer view generator: produces both full views and sliced sub-views with non-zero start/end.
(define prop.view
  MaxLen ->
    (let BytesGen (prop.bytes MaxLen)
      (/. S (let Raw (BytesGen S)
                 N (shen-jit.bytes-length Raw)
                 Sliced (and (> N 0) (= (draw-nat S 2) 1))
              (if Sliced
                  (let Start (draw-nat S N)
                       Len (draw-nat S (- N Start))
                    (buffer.make Raw Start (+ Start Len)))
                  (buffer.make Raw 0 N))))))

(define prop.ascii
  MaxLen ->
    (/. S (let N (draw-length S MaxLen)
               B (shen-jit.bytes N)
               _ (fill-ascii B S 0 N)
            (shen-jit.bytes->string B 0 N))))

(define fill-ascii
  B _ I N -> B where (= I N)
  B S I N -> (do (shen-jit.u8! B I (+ 32 (draw-nat S 94))) (fill-ascii B S (+ I 1) N)))

\\ Arbitrary NUL-free ASCII/UTF-8-safe byte string (including quotes, backslashes, control chars).
(define prop.string
  MaxLen ->
    (/. S (let N (draw-length S MaxLen)
               B (shen-jit.bytes N)
               _ (fill-str-bytes B S 0 N)
            (shen-jit.bytes->string B 0 N))))

(define fill-str-bytes
  B _ I N -> B where (= I N)
  B S I N -> (let Tag (draw-nat S 7)
                  C (cases (= Tag 0) (+ 97 (draw-nat S 25))
                           (= Tag 1) (nth (+ (draw-nat S 6) 1) [10 13 9 32 34 92 127])
                           true (+ 32 (draw-nat S 94)))
               (do (shen-jit.u8! B I C) (fill-str-bytes B S (+ I 1) N))))

(define prop.symbol
  -> (/. S (let Len (+ 1 (draw-nat S 8))
                B (shen-jit.bytes Len)
                _ (fill-sym-bytes B S 0 Len)
             (intern (shen-jit.bytes->string B 0 Len)))))

(define fill-sym-bytes
  B _ I N -> B where (= I N)
  B S I N -> (do (shen-jit.u8! B I (+ 97 (draw-nat S 25))) (fill-sym-bytes B S (+ I 1) N)))

\\ ---------------------------------------------------------------------------
\\ Combinators.

(define constant
  X -> (/. S X))

(define one-of
  [] -> (error "prop: one-of requires a non-empty list of generators")
  Gens -> (let N (- (length Gens) 1)
            (/. S ((nth (+ (draw-nat S N) 1) Gens) S))))

\\ Weighted choice: list of (@p Weight Gen) pairs with Weight > 0.
(define frequency
  [] -> (error "prop: frequency requires a non-empty list")
  Weighted ->
    (let Total (sum-weights Weighted 0)
         _ (if (> Total 0) true (error "prop: frequency weights must be positive"))
      (/. S (let Pick (draw-nat S (- Total 1))
              ((pick-weighted Weighted Pick) S)))))

(define sum-weights
  [] Acc -> Acc
  [(@p W _) | Rest] Acc -> (if (and (shen-jit.fixnum? W) (> W 0))
                               (sum-weights Rest (+ Acc W))
                               (error "prop: frequency weight ~S must be positive" W))
  [Bad | _] _ -> (error "prop: frequency entry ~S must be (@p Weight Gen)" Bad))

(define pick-weighted
  [(@p _ G)] _ -> G
  [(@p W G) | Rest] Pick -> (if (< Pick W) G (pick-weighted Rest (- Pick W))))

(define prop.map
  F Gen -> (/. S (F (Gen S))))

(define prop.bind
  Gen F -> (/. S ((F (Gen S)) S)))

(define such-that
  Pred Gen -> (/. S (let X (Gen S)
                      (if (Pred X) X (raise-discard)))))

(define prop.pair
  GenA GenB -> (/. S (@p (GenA S) (GenB S))))

(define prop.tuple
  Gens -> (/. S (run-tuple Gens S)))

(define run-tuple
  [] _ -> []
  [G | Gs] S -> (let X (G S) [X | (run-tuple Gs S)]))

(define prop.list-of-length
  N Gen -> (/. S (run-repeat N Gen S [])))

(define run-repeat
  0 _ _ Acc -> (reverse Acc)
  N Gen S Acc -> (let X (Gen S) (run-repeat (- N 1) Gen S [X | Acc])))

(define prop.list
  MaxLen Gen -> (/. S (let N (draw-length S MaxLen)
                        (run-repeat N Gen S []))))

(define prop.vector
  MaxLen Gen -> (/. S (let N (draw-length S MaxLen)
                           V (vector N)
                        (fill-vec V Gen S 1 N))))

(define fill-vec
  V _ _ I N -> V where (> I N)
  V Gen S I N -> (do (vector-> V I (Gen S)) (fill-vec V Gen S (+ I 1) N)))

(define prop.option
  Gen -> (/. S (if (= (draw-nat S 3) 0) (option.none) (option.some (Gen S)))))

\\ ---------------------------------------------------------------------------
\\ Choice-stream shrinking.
\\
\\ A candidate choice vector reproduces failure if replaying Gen and Pred either returns false
\\ or raises a non-internal error. A candidate on which Gen itself raises, discards or overruns is
\\ invalid, not a reproduction: in a trial, a generator's error is its own, not the property's.
\\ So is one Pred discards, as a trial passes over it.

(define eval-candidate
  Gen Pred Vec Len ->
    (trap-error
      (let S (replay-stream Vec Len)
           Val (Gen S)
           Used (cstream.pos S)
        (trap-error
          (if (Pred Val)
              [pass Val "" Used]
              [fail Val "" Used])
          (/. E (let Msg (error-to-string E)
                  (if (= Msg "prop:discard") [skip none "" 0] [fail Val Msg Used])))))
      (/. E [skip none "" 0])))

\\ Build a new absvector skipping range [Start, Start + Count).
(define vec-delete
  Vec Len Start Count ->
    (let NewLen (- Len Count)
         Out (absvector NewLen)
         _ (vec-copy Vec 0 Out 0 Start)
         _ (vec-copy Vec (+ Start Count) Out Start (- Len (+ Start Count)))
      [Out NewLen]))

(define vec-copy
  _ _ _ _ 0 -> skip
  Src SI Dst DI N -> (do (address-> Dst DI (<-address Src SI))
                         (vec-copy Src (+ SI 1) Dst (+ DI 1) (- N 1))))

(define vec-clone
  Vec Len -> (let Out (absvector Len)
                  _ (vec-copy Vec 0 Out 0 Len)
               Out))

(define vec-zero-range
  Vec Len Start Count ->
    (let Out (vec-clone Vec Len)
         _ (zero-fill Out Start Count)
      Out))

(define zero-fill
  _ _ 0 -> skip
  V I N -> (do (address-> V I 0) (zero-fill V (+ I 1) (- N 1))))

(define vec-set-copy
  Vec Len Idx Val ->
    (let Out (vec-clone Vec Len)
         _ (address-> Out Idx Val)
      Out))

(define vec-slice
  Vec NewLen -> (let Out (absvector NewLen)
                     _ (vec-copy Vec 0 Out 0 NewLen)
                  Out))

\\ State of shrinking: [Vec Len BestVal BestErr Budget Changed]
(define shrink
  Gen Pred Vec Len Val Err Budget ->
    (shrink-loop Gen Pred [Vec Len Val Err Budget true]))

(define shrink-loop
  _ _ [Vec Len Val Err Budget false] -> [Val Err]
  _ _ [Vec Len Val Err Budget _] -> [Val Err] where (<= Budget 0)
  Gen Pred [Vec Len Val Err Budget true] ->
    (let S0 [Vec Len Val Err Budget false]
         S1 (shrink-deletes Gen Pred [8 4 2 1] S0)
         S2 (shrink-zeros Gen Pred [4 2 1] S1)
         S3 (shrink-elems Gen Pred 0 S2)
      (shrink-loop Gen Pred S3)))

(define shrink-deletes
  _ _ [] State -> State
  _ _ _ [Vec Len Val Err Budget Ch] -> [Vec Len Val Err Budget Ch] where (<= Budget 0)
  Gen Pred [K | Ks] State -> (shrink-deletes Gen Pred Ks (shrink-delete-k Gen Pred K 0 State)))

(define shrink-delete-k
  _ _ _ _ [Vec Len Val Err Budget Ch] -> [Vec Len Val Err Budget Ch] where (<= Budget 0)
  _ _ K I [Vec Len Val Err Budget Ch] -> [Vec Len Val Err Budget Ch] where (> (+ I K) Len)
  Gen Pred K I [Vec Len Val Err Budget Ch] ->
    (let Pair (vec-delete Vec Len I K)
         CVec (hd Pair)
         CLen (hd (tl Pair))
         Res (eval-candidate Gen Pred CVec CLen)
         B (- Budget 1)
      (if (= (hd Res) fail)
          (let Used (nth 4 Res)
               Trimmed (if (< Used CLen) (vec-slice CVec Used) CVec)
               TLen (if (< Used CLen) Used CLen)
            (shrink-delete-k Gen Pred K I [Trimmed TLen (nth 2 Res) (nth 3 Res) B true]))
          (shrink-delete-k Gen Pred K (+ I 1) [Vec Len Val Err B Ch]))))

(define shrink-zeros
  _ _ [] State -> State
  _ _ _ [Vec Len Val Err Budget Ch] -> [Vec Len Val Err Budget Ch] where (<= Budget 0)
  Gen Pred [K | Ks] State -> (shrink-zeros Gen Pred Ks (shrink-zero-k Gen Pred K 0 State)))

(define all-zero?
  _ _ 0 -> true
  V I N -> (and (= (<-address V I) 0) (all-zero? V (+ I 1) (- N 1))))

(define shrink-zero-k
  _ _ _ _ [Vec Len Val Err Budget Ch] -> [Vec Len Val Err Budget Ch] where (<= Budget 0)
  _ _ K I [Vec Len Val Err Budget Ch] -> [Vec Len Val Err Budget Ch] where (> (+ I K) Len)
  Gen Pred K I [Vec Len Val Err Budget Ch] ->
    (if (all-zero? Vec I K)
        (shrink-zero-k Gen Pred K (+ I 1) [Vec Len Val Err Budget Ch])
        (let CVec (vec-zero-range Vec Len I K)
             Res (eval-candidate Gen Pred CVec Len)
             B (- Budget 1)
          (if (= (hd Res) fail)
              (let Used (nth 4 Res)
                   Trimmed (if (< Used Len) (vec-slice CVec Used) CVec)
                   TLen (if (< Used Len) Used Len)
                (shrink-zero-k Gen Pred K (+ I 1) [Trimmed TLen (nth 2 Res) (nth 3 Res) B true]))
              (shrink-zero-k Gen Pred K (+ I 1) [Vec Len Val Err B Ch])))))

(define shrink-elems
  _ _ _ [Vec Len Val Err Budget Ch] -> [Vec Len Val Err Budget Ch] where (<= Budget 0)
  _ _ I [Vec Len Val Err Budget Ch] -> [Vec Len Val Err Budget Ch] where (>= I Len)
  Gen Pred I [Vec Len Val Err Budget Ch] ->
    (let Cur (<-address Vec I)
      (if (= Cur 0)
          (shrink-elems Gen Pred (+ I 1) [Vec Len Val Err Budget Ch])
          (let Next (shrink-elem-bin Gen Pred I 0 Cur [Vec Len Val Err Budget Ch])
               Next2 (if (and (< I (nth 2 Next)) (= (<-address (hd Next) I) Cur))
                         (shrink-elem-step Gen Pred I [1 2] Next)
                         Next)
            (shrink-elems Gen Pred (+ I 1) Next2)))))

\\ Small decrements (Cur - 1, Cur - 2) to step over parity/such-that gaps where binary search lands
\\ on discarded candidates.
(define shrink-elem-step
  _ _ _ [] State -> State
  _ _ _ _ [Vec Len Val Err Budget Ch] -> [Vec Len Val Err Budget Ch] where (<= Budget 0)
  Gen Pred I [D | Ds] [Vec Len Val Err Budget Ch] ->
    (let Cur (<-address Vec I)
      (if (< Cur D)
          (shrink-elem-step Gen Pred I Ds [Vec Len Val Err Budget Ch])
          (let Try (- Cur D)
               CVec (vec-set-copy Vec Len I Try)
               Res (eval-candidate Gen Pred CVec Len)
               B (- Budget 1)
            (if (= (hd Res) fail)
                (let Used (nth 4 Res)
                     Trimmed (if (< Used Len) (vec-slice CVec Used) CVec)
                     TLen (if (< Used Len) Used Len)
                  [Trimmed TLen (nth 2 Res) (nth 3 Res) B true])
                (shrink-elem-step Gen Pred I Ds [Vec Len Val Err B Ch]))))))

\\ Binary search choice Vec[I] down toward Lo (starting at 0).
(define shrink-elem-bin
  _ _ _ _ _ [Vec Len Val Err Budget Ch] -> [Vec Len Val Err Budget Ch] where (<= Budget 0)
  _ _ _ Lo Hi State -> State where (>= Lo Hi)
  Gen Pred I Lo Hi [Vec Len Val Err Budget Ch] ->
    (let Mid (if (= Lo 0) (if (= Hi 1) 0 (shen-jit.shift-right Hi 1))
                 (+ Lo (shen-jit.shift-right (- Hi Lo) 1)))
         Try (if (= Lo 0) (if (> Hi 1) Mid 0) Mid)
         CVec (vec-set-copy Vec Len I Try)
         Res (eval-candidate Gen Pred CVec Len)
         B (- Budget 1)
      (if (= (hd Res) fail)
          (let Used (nth 4 Res)
               Trimmed (if (< Used Len) (vec-slice CVec Used) CVec)
               TLen (if (< Used Len) Used Len)
               NextState [Trimmed TLen (nth 2 Res) (nth 3 Res) B true]
            (if (< I TLen)
                (shrink-elem-bin Gen Pred I Lo Try NextState)
                NextState))
          (shrink-elem-bin Gen Pred I (+ Try 1) Hi [Vec Len Val Err B Ch]))))

\\ ---------------------------------------------------------------------------
\\ Property runner and sampler.

(define check
  Name Trials Gen Pred -> (check-seed Name 1 Trials Gen Pred))

(define check-seed
  Name Seed Trials Gen Pred ->
    (do (if (and (shen-jit.fixnum? Trials) (>= Trials 0))
            true
            (error "prop: trials ~S must be a non-negative fixnum" Trials))
        (if (shen-jit.fixnum? Seed)
            true
            (error "prop: seed ~S must be a fixnum" Seed))
        (run-trials Name Seed Trials 1 0 (+ (* Trials 10) 100) (rng-new Seed) Gen Pred)))

(define run-trials
  Name Seed Trials I _ _ _ _ _ -> (:passed name <- Name trials <- Trials seed <- Seed)
      where (> I Trials)
  Name Seed Trials I Discards MaxDiscards Rng Gen Pred ->
    (if (> Discards MaxDiscards)
        (error "prop: ~A exceeded ~A discarded trials (such-that filter too strict)" Name MaxDiscards)
        (let S (draw-stream Rng (max-draws))
             GenRes (trap-error [ok (Gen S)]
                      (/. E (let Msg (error-to-string E)
                              (if (= Msg "prop:discard") [skip Msg] [err Msg]))))
          (cases (= (hd GenRes) skip)
                   (run-trials Name Seed Trials I (+ Discards 1) MaxDiscards Rng Gen Pred)
                 (= (hd GenRes) err)
                   (if (= (hd (tl GenRes)) "prop:overrun")
                       (overrun Name)
                       (error "prop: generator raised in ~A: ~A" Name (hd (tl GenRes))))
                 true
                   (let Val (hd (tl GenRes))
                        PredRes (trap-error (if (Pred Val) [ok ""] [fail ""])
                                  (/. E (let Msg (error-to-string E)
                                          (if (= Msg "prop:discard") [skip ""] [fail Msg]))))
                     (cases (= (hd PredRes) skip)
                              (run-trials Name Seed Trials I (+ Discards 1) MaxDiscards Rng Gen Pred)
                            (= (hd PredRes) ok)
                              (run-trials Name Seed Trials (+ I 1) Discards MaxDiscards Rng Gen Pred)
                            true
                              (let Err (hd (tl PredRes))
                                   N (cstream.pos S)
                                   Vec (choices-vector (cstream.choices S) N)
                                   Shrunk (shrink Gen Pred Vec N Val Err 500)
                                (:failed name <- Name seed <- Seed trial <- I
                                         original <- Val shrunk <- (hd Shrunk) error <- (hd (tl Shrunk))))))))))

(define sample
  Seed Count Gen ->
    (let Rng (rng-new Seed)
      (sample-loop Count 0 (+ (* Count 10) 100) Rng Gen [])))

(define sample-loop
  0 _ _ _ _ Acc -> (reverse Acc)
  Count Discards MaxDiscards Rng Gen Acc ->
    (if (> Discards MaxDiscards)
        (error "prop: sample exceeded ~A discarded draws" MaxDiscards)
        (let S (draw-stream Rng (max-draws))
             Res (trap-error [ok (Gen S)]
                   (/. E (let Msg (error-to-string E)
                           (cases (= Msg "prop:discard") [skip none]
                                  (= Msg "prop:overrun") (overrun "sample")
                                  true (simple-error Msg)))))
          (if (= (hd Res) skip)
              (sample-loop Count (+ Discards 1) MaxDiscards Rng Gen Acc)
              (sample-loop (- Count 1) Discards MaxDiscards Rng Gen [(hd (tl Res)) | Acc])))))

\\ ---------------------------------------------------------------------------
\\ Types and declarations for typed clients.

\\ A generator is a function of the choices it draws from, which the declarations below write in the
\\ long form, as declare keeps a type as it is written; (result A) is what a property over values of
\\ type A gave, which only check and check-seed make.
(synonyms (gen A) (choices --> A))

(datatype t
  X : passed;
  ___________________
  X : (- (result A));

  X : failed;
  ___________________
  X : (- (result A));)

(declare draw-nat [choices --> [fixnum --> fixnum]])

(declare passed? [[result A] --> boolean])
(declare failed? [[result A] --> boolean])
(declare name [[result A] --> string])
(declare trials [[result A] --> fixnum])
(declare seed [[result A] --> fixnum])
(declare trial [[result A] --> fixnum])
(declare original [[result A] --> A])
(declare shrunk [[result A] --> A])
(declare error-text [[result A] --> string])
(declare format [[result A] --> string])

(declare check [string --> [fixnum --> [[choices --> A] --> [[A --> boolean] --> [result A]]]]])
(declare check-seed [string --> [fixnum --> [fixnum --> [[choices --> A] --> [[A --> boolean] --> [result A]]]]]])
(declare sample [fixnum --> [fixnum --> [[choices --> A] --> [list A]]]])

(declare prop.bool [--> [choices --> boolean]])
(declare prop.fixnum [--> [choices --> fixnum]])
(declare prop.fixnum-range [fixnum --> [fixnum --> [choices --> fixnum]]])
(declare prop.float [--> [choices --> float]])
(declare prop.finite-float [--> [choices --> float]])
(declare prop.byte [--> [choices --> fixnum]])
(declare prop.bytes [fixnum --> [choices --> buffer.storage]])
(declare prop.view [fixnum --> [choices --> buffer.view]])
(declare prop.string [fixnum --> [choices --> string]])
(declare prop.ascii [fixnum --> [choices --> string]])
(declare prop.symbol [--> [choices --> symbol]])

(declare constant [A --> [choices --> A]])
(declare one-of [[list [choices --> A]] --> [choices --> A]])
(declare frequency [[list [fixnum * [choices --> A]]] --> [choices --> A]])
(declare prop.map [[A --> B] --> [[choices --> A] --> [choices --> B]]])
(declare prop.bind [[choices --> A] --> [[A --> [choices --> B]] --> [choices --> B]]])
(declare such-that [[A --> boolean] --> [[choices --> A] --> [choices --> A]]])
(declare prop.pair [[choices --> A] --> [[choices --> B] --> [choices --> [A * B]]]])
(declare prop.list [fixnum --> [[choices --> A] --> [choices --> [list A]]]])
(declare prop.list-of-length [fixnum --> [[choices --> A] --> [choices --> [list A]]]])
(declare prop.vector [fixnum --> [[choices --> A] --> [choices --> [vector A]]]])
(declare prop.option [[choices --> A] --> [choices --> [option.t A]]])

(preclude [cstream.%match])

)
