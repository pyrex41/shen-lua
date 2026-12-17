\\ Differential property tests for lib/regex over lib/prop.shen.
\\ 1. Independent recursive backtracking oracle on small random SREs & inputs.
\\ 2. DFA + SIMD prefilter vs forced PikeVM equivalence on assertion-free random SREs.
\\ 3. SRE -> regex string -> regex.parse round-trip equivalence.
\\   build/shen-jit eval -m regex -m prop -l tests/regex_prop.shen

(set rxp.*passed* 0)
(set rxp.*failed* 0)

(define rxp.check
  Name Expected Got -> (if (= Expected Got)
                           (set rxp.*passed* (+ 1 (value rxp.*passed*)))
                           (do (output "FAIL ~A: expected ~S, got ~S~%" Name Expected Got)
                               (set rxp.*failed* (+ 1 (value rxp.*failed*))))))

(define rxp.check-prop
  Name Res -> (if (prop.passed? Res)
                  (set rxp.*passed* (+ 1 (value rxp.*passed*)))
                  (do (output "FAIL ~A~%~A~%" Name (prop.format Res))
                      (set rxp.*failed* (+ 1 (value rxp.*failed*))))))

(define rxp.elements
  Xs -> (prop.one-of (map (fn prop.constant) Xs)))

\\ ---------------------------------------------------------------------------
\\ Independent reference backtracking matcher over SREs (leftmost-first).
\\ Works on small inputs and bounded repetitions; shares no code with NFA/DFA/PikeVM.

(define rxp.word-byte?
  B -> (or (and (>= B 48) (<= B 57))
           (and (>= B 65) (<= B 90))
           (and (>= B 97) (<= B 122))
           (= B 95)))

(define rxp.at-word?
  S I N -> (and (>= I 0) (< I N) (rxp.word-byte? (shen-jit.u8 S I))))

\\ Under Fold a class holds a byte when it holds either case of it, and [not C] holds what C
\\ does not: (?i)[^a] holds neither a nor A.
(define rxp.in-class?
  B [not C] Fold -> (not (rxp.in-class? B C Fold))
  B C true -> (or (rxp.in-leaf? B C) (rxp.in-leaf? (rxp.other-case B) C))
  B C false -> (rxp.in-leaf? B C))

(define rxp.other-case
  B -> (cases (and (>= B 65) (<= B 90)) (+ B 32)
              (and (>= B 97) (<= B 122)) (- B 32)
              true B))

(define rxp.in-leaf?
  B any -> (not (= B 10))
  _ any-byte -> true
  B digit -> (and (>= B 48) (<= B 57))
  B lower -> (and (>= B 97) (<= B 122))
  B upper -> (and (>= B 65) (<= B 90))
  B word -> (rxp.word-byte? B)
  B space -> (or (= B 32) (and (>= B 9) (<= B 13)))
  B [range Lo Hi] -> (and (>= B Lo) (<= B Hi))
  B [set Str] -> (rxp.str-has-byte? Str 0 (shen-jit.bytes-length Str) B)
  B C -> (= B C) where (shen-jit.fixnum? C)
  _ _ -> false)

(define rxp.str-has-byte?
  _ I N _ -> false where (>= I N)
  S I N B -> (if (= (shen-jit.u8 S I) B) true (rxp.str-has-byte? S (+ I 1) N B)))

(define rxp.fold-byte?
  B Target false -> (= B Target)
  B Target true -> (or (= B Target)
                       (and (>= Target 97) (<= Target 122) (= B (- Target 32)))
                       (and (>= Target 65) (<= Target 90) (= B (+ Target 32)))))

\\ Continuation-passing backtracking matcher:
\\ (rxp.bt Pat S Pos N Fold Cont) calls (Cont EndPos) in exact leftmost-first priority order,
\\ returning the first non-none result.
(define rxp.bt
  empty _ Pos _ _ Cont -> (Cont Pos)
  fail _ _ _ _ _ -> none
  bos _ Pos _ _ Cont -> (if (= Pos 0) (Cont Pos) none)
  eos _ Pos N _ Cont -> (if (= Pos N) (Cont Pos) none)
  bol S Pos _ _ Cont -> (if (or (= Pos 0) (= (shen-jit.u8 S (- Pos 1)) 10)) (Cont Pos) none)
  eol S Pos N _ Cont -> (if (or (= Pos N) (= (shen-jit.u8 S Pos) 10)) (Cont Pos) none)
  wb S Pos N _ Cont -> (if (not (= (rxp.at-word? S (- Pos 1) N) (rxp.at-word? S Pos N))) (Cont Pos) none)
  nwb S Pos N _ Cont -> (if (= (rxp.at-word? S (- Pos 1) N) (rxp.at-word? S Pos N)) (Cont Pos) none)
  B S Pos N Fold Cont ->
    (if (and (< Pos N) (rxp.fold-byte? (shen-jit.u8 S Pos) B Fold))
        (Cont (+ Pos 1))
        none)
    where (shen-jit.fixnum? B)
  Str S Pos N Fold Cont ->
    (rxp.bt-str Str 0 (shen-jit.bytes-length Str) S Pos N Fold Cont)
    where (string? Str)
  [seq] _ Pos _ _ Cont -> (Cont Pos)
  [seq P | Rest] S Pos N Fold Cont ->
    (rxp.bt P S Pos N Fold (/. P1 (rxp.bt [seq | Rest] S P1 N Fold Cont)))
  [or] _ _ _ _ _ -> none
  [or P | Rest] S Pos N Fold Cont ->
    (let R1 (rxp.bt P S Pos N Fold Cont)
      (if (= R1 none) (rxp.bt [or | Rest] S Pos N Fold Cont) R1))
  [* P] S Pos N Fold Cont -> (rxp.bt-star P S Pos N Fold true -1 Cont)
  [*? P] S Pos N Fold Cont -> (rxp.bt-star P S Pos N Fold false -1 Cont)
  [+ P] S Pos N Fold Cont ->
    (rxp.bt P S Pos N Fold (/. P1 (rxp.bt-star P S P1 N Fold true -1 Cont)))
  [+? P] S Pos N Fold Cont ->
    (rxp.bt P S Pos N Fold (/. P1 (rxp.bt-star P S P1 N Fold false -1 Cont)))
  [? P] S Pos N Fold Cont ->
    (let R1 (rxp.bt P S Pos N Fold Cont)
      (if (= R1 none) (Cont Pos) R1))
  [?? P] S Pos N Fold Cont ->
    (let R1 (Cont Pos)
      (if (= R1 none) (rxp.bt P S Pos N Fold Cont) R1))
  [repeat M Max P] S Pos N Fold Cont -> (rxp.bt-rep M Max true P S Pos N Fold Cont)
  [repeat? M Max P] S Pos N Fold Cont -> (rxp.bt-rep M Max false P S Pos N Fold Cont)
  [cap P] S Pos N Fold Cont -> (rxp.bt P S Pos N Fold Cont)
  [nocase P] S Pos N _ Cont -> (rxp.bt P S Pos N true Cont)
  Cls S Pos N Fold Cont ->
    (if (and (< Pos N) (rxp.in-class? (shen-jit.u8 S Pos) Cls Fold))
        (Cont (+ Pos 1))
        none))

(define rxp.bt-str
  _ I M _ Pos _ _ Cont -> (Cont Pos) where (>= I M)
  Str I M S Pos N Fold Cont ->
    (if (and (< Pos N) (rxp.fold-byte? (shen-jit.u8 S Pos) (shen-jit.u8 Str I) Fold))
        (rxp.bt-str Str (+ I 1) M S (+ Pos 1) N Fold Cont)
        none))

\\ RE2 / Thompson NFA repetition semantics: each iteration of * must advance Pos (otherwise
\\ that empty iteration is skipped so later alternatives in P are tried before exiting *).
(define rxp.bt-star
  P S Pos N Fold true LastPos Cont ->
    (let R1 (if (= Pos LastPos)
                none
                (rxp.bt P S Pos N Fold
                  (/. P1 (if (= P1 Pos) none (rxp.bt-star P S P1 N Fold true Pos Cont)))))
      (if (= R1 none) (Cont Pos) R1))
  P S Pos N Fold false LastPos Cont ->
    (let R1 (Cont Pos)
      (if (not (= R1 none))
          R1
          (if (= Pos LastPos)
              none
              (rxp.bt P S Pos N Fold
                (/. P1 (if (= P1 Pos) none (rxp.bt-star P S P1 N Fold false Pos Cont))))))))

(define rxp.bt-rep
  0 0 _ _ _ Pos _ _ Cont -> (Cont Pos)
  0 Max true P S Pos N Fold Cont ->
    (let R1 (rxp.bt P S Pos N Fold (/. P1 (rxp.bt-rep 0 (- Max 1) true P S P1 N Fold Cont)))
      (if (= R1 none) (Cont Pos) R1))
  0 Max false P S Pos N Fold Cont ->
    (let R1 (Cont Pos)
      (if (= R1 none)
          (rxp.bt P S Pos N Fold (/. P1 (rxp.bt-rep 0 (- Max 1) false P S P1 N Fold Cont)))
          R1))
  Min Max G P S Pos N Fold Cont ->
    (rxp.bt P S Pos N Fold (/. P1 (rxp.bt-rep (- Min 1) (- Max 1) G P S P1 N Fold Cont))))

(define rxp.oracle-match?
  Pat Str -> (let N (shen-jit.bytes-length Str)
               (not (= (rxp.bt Pat Str 0 N false (/. End (if (= End N) End none))) none))))

(define rxp.oracle-find
  Pat Str -> (rxp.oracle-find-at Pat Str 0 (shen-jit.bytes-length Str)))

(define rxp.oracle-find-at
  _ _ Pos N -> (option.none) where (> Pos N)
  Pat Str Pos N -> (let Res (rxp.bt Pat Str Pos N false (/. End End))
                     (if (= Res none)
                         (rxp.oracle-find-at Pat Str (+ Pos 1) N)
                         (option.some (@p Pos Res)))))

\\ ---------------------------------------------------------------------------
\\ Generators for random SRE patterns and small inputs.

(define rxp.join
  [] -> ""
  [S | Rest] -> (cn S (rxp.join Rest)))

(define rxp.input-gen
  -> (prop.map (fn rxp.join)
       (prop.list 10 (rxp.elements ["a" "b" "c" "A" "0" " " "c#10;"]))))

(define rxp.leaf-gen
  AllowAssert ->
    (prop.bind (prop.fixnum-range 0 (if AllowAssert 9 6))
      (/. Tag (rxp.leaf-by-tag Tag))))

(define rxp.leaf-by-tag
  0 -> (rxp.elements ["a" "b" "c" "ab" "ba" ""])
  1 -> (rxp.elements [any any-byte digit lower word space [not digit] [not word] [not space] [not lower]])
  2 -> (prop.constant [set "ab"])
  3 -> (prop.constant [not [set "a"]])
  4 -> (prop.constant [range 97 98])
  5 -> (rxp.elements [[nocase "a"] [nocase [not [set "aB"]]] [nocase [not lower]] [nocase [range 97 98]]])
  6 -> (rxp.elements [97 98 65])
  7 -> (rxp.elements [bos eos])
  8 -> (rxp.elements [bol eol])
  _ -> (rxp.elements [wb nwb]))

(define rxp.bin
  Op L R -> (prop.map (/. P [Op (hd P) (hd (tl P))]) (prop.tuple [L R])))

(define rxp.sre-gen
  0 AllowAssert -> (rxp.leaf-gen AllowAssert)
  D AllowAssert ->
    (let Sub (rxp.sre-gen (- D 1) AllowAssert)
         NoAssertSub (rxp.sre-gen (- D 1) false)
      (prop.bind (prop.fixnum-range 0 9)
        (/. Tag (rxp.sre-by-tag Tag AllowAssert Sub NoAssertSub)))))

(define rxp.sre-by-tag
  0 AllowAssert _ _ -> (rxp.leaf-gen AllowAssert)
  1 _ Sub _         -> (rxp.bin seq Sub Sub)
  2 _ Sub _         -> (rxp.bin or Sub Sub)
  3 _ _   NoA       -> (prop.map (/. P [* P]) NoA)
  4 _ _   NoA       -> (prop.map (/. P [*? P]) NoA)
  5 _ _   NoA       -> (prop.map (/. P [+ P]) NoA)
  6 _ _   NoA       -> (prop.map (/. P [+? P]) NoA)
  7 _ _   NoA       -> (prop.map (/. P [? P]) NoA)
  8 _ _   NoA       -> (prop.map (/. P [?? P]) NoA)
  _ _ Sub _         -> (prop.map (/. P [cap P]) Sub))

(define rxp.nullable?
  empty -> true
  "" -> true
  bos -> true
  eos -> true
  bol -> true
  eol -> true
  wb -> true
  nwb -> true
  [seq A B] -> (and (rxp.nullable? A) (rxp.nullable? B))
  [or A B] -> (or (rxp.nullable? A) (rxp.nullable? B))
  [* _] -> true
  [*? _] -> true
  [? _] -> true
  [?? _] -> true
  [+ P] -> (rxp.nullable? P)
  [+? P] -> (rxp.nullable? P)
  [cap P] -> (rxp.nullable? P)
  [nocase P] -> (rxp.nullable? P)
  _ -> false)

(define rxp.no-nullable-loop?
  [* P] -> (and (not (rxp.nullable? P)) (rxp.no-nullable-loop? P))
  [*? P] -> (and (not (rxp.nullable? P)) (rxp.no-nullable-loop? P))
  [+ P] -> (and (not (rxp.nullable? P)) (rxp.no-nullable-loop? P))
  [+? P] -> (and (not (rxp.nullable? P)) (rxp.no-nullable-loop? P))
  [seq A B] -> (and (rxp.no-nullable-loop? A) (rxp.no-nullable-loop? B))
  [or A B] -> (and (rxp.no-nullable-loop? A) (rxp.no-nullable-loop? B))
  [? P] -> (rxp.no-nullable-loop? P)
  [?? P] -> (rxp.no-nullable-loop? P)
  [cap P] -> (rxp.no-nullable-loop? P)
  [nocase P] -> (rxp.no-nullable-loop? P)
  _ -> true)

\\ ---------------------------------------------------------------------------
\\ Property 1: lib/regex matches independent backtracking oracle on random SREs & inputs
\\ (for patterns without nullable loop bodies, where Thompson NFA and backtracking agree identically).

(define rxp.all?
  _ [] -> true
  F [X | Xs] -> (if (F X) (rxp.all? F Xs) false))

(rxp.check-prop "regex match-string? and find-string agree with backtracking oracle"
  (prop.check-seed "regex vs backtracking oracle" 8101 150
    (prop.tuple [(prop.such-that (fn rxp.no-nullable-loop?) (rxp.sre-gen 2 true))
                 (prop.list-of-length 6 (rxp.input-gen))])
    (/. Case
      (let Pat (nth 1 Case)
           Inputs (nth 2 Case)
           R (regex.sre Pat)
        (rxp.all?
          (/. S (let M1 (regex.match-string? R S)
                     M2 (rxp.oracle-match? Pat S)
                     F1 (regex.find-string R S)
                     F2 (rxp.oracle-find Pat S)
                     Caps (regex.captures-string R S)
                     Cap0Ok (if (empty? F1)
                                (empty? Caps)
                                (and (cons? Caps) (= (hd (hd Caps)) F1)))
                  (and (= M1 M2) (= F1 F2) Cap0Ok)))
          Inputs)))))

\\ ---------------------------------------------------------------------------
\\ Property 2: DFA + SIMD prefilter matches forced PikeVM identically on assertion-free SREs.

(rxp.check-prop "DFA + prefilter agrees identically with forced PikeVM"
  (prop.check-seed "dfa vs pikevm" 8102 150
    (prop.tuple [(rxp.sre-gen 2 false) (prop.list-of-length 6 (rxp.input-gen))])
    (/. Case
      (let Pat (nth 1 Case)
           Inputs (nth 2 Case)
           R (regex.sre Pat)
           Nfa (regex.t.nfa R)
        (and (regex.dfa? R)
             (rxp.all?
               (/. S (let Len (shen-jit.bytes-length S)
                          DfaM (regex.match-string? R S)
                          PikeM (not (= (regex.pike-run Nfa S 0 Len 0 true true false 0 0 "" none) none))
                          DfaF (regex.find-string R S)
                          PikeRaw (regex.pike-run Nfa S 0 Len 0 false false false 0 0 "" none)
                          PikeF (if (= PikeRaw none) (option.none)
                                    (option.some (@p (nth 1 PikeRaw) (nth 2 PikeRaw))))
                       (and (= DfaM PikeM) (= DfaF PikeF))))
               Inputs))))))

\\ ---------------------------------------------------------------------------
\\ Property 3: SRE -> regex string -> regex.parse -> regex.compile agrees with regex.sre.

(define rxp.sre->str
  empty -> ""
  any -> "."
  any-byte -> "(?s:.)"
  digit -> "\d"
  lower -> "[a-z]"
  word -> "\w"
  space -> "\s"
  bos -> "\A"
  eos -> "\z"
  bol -> "(?m:^)"
  eol -> "(?m:$)"
  wb -> "\b"
  nwb -> "\B"
  97 -> "a"
  98 -> "b"
  65 -> "A"
  S -> S where (string? S)
  [set Str] -> (cn "[" (cn Str "]"))
  [not [set Str]] -> (cn "[^" (cn Str "]"))
  [not digit] -> "[\D]"
  [not word] -> "[\W]"
  [not space] -> "[\S]"
  [not lower] -> "[^[:lower:]]"
  [range 97 98] -> "[a-b]"
  [nocase P] -> (cn "(?i:" (cn (rxp.sre->str P) ")"))
  [seq A B] -> (cn "(?:" (cn (rxp.sre->str A) (cn (rxp.sre->str B) ")")))
  [or A B] -> (cn "(?:" (cn (rxp.sre->str A) (cn "|" (cn (rxp.sre->str B) ")"))))
  [* P] -> (cn "(?:" (cn (rxp.sre->str P) ")*"))
  [*? P] -> (cn "(?:" (cn (rxp.sre->str P) ")*?"))
  [+ P] -> (cn "(?:" (cn (rxp.sre->str P) ")+"))
  [+? P] -> (cn "(?:" (cn (rxp.sre->str P) ")+?"))
  [? P] -> (cn "(?:" (cn (rxp.sre->str P) ")?"))
  [?? P] -> (cn "(?:" (cn (rxp.sre->str P) ")??"))
  [cap P] -> (cn "(" (cn (rxp.sre->str P) ")")))

(rxp.check-prop "string parser produces same matches and captures as SRE"
  (prop.check-seed "sre vs string syntax" 8103 120
    (prop.tuple [(rxp.sre-gen 2 true) (prop.list-of-length 5 (rxp.input-gen))])
    (/. Case
      (let Pat (nth 1 Case)
           Inputs (nth 2 Case)
           R1 (regex.sre Pat)
           R2 (regex.compile (rxp.sre->str Pat))
        (rxp.all?
          (/. S (and (= (regex.match-string? R1 S) (regex.match-string? R2 S))
                     (= (regex.find-string R1 S) (regex.find-string R2 S))
                     (= (regex.captures-string R1 S) (regex.captures-string R2 S))))
          Inputs)))))

\\ ---------------------------------------------------------------------------
\\ Property 4: the PikeVM's prefilter jumps change no result, with assertions and captures.

(define rxp.same-slots?
  none none _ -> true
  none _ _ -> false
  _ none _ -> false
  A B N -> (= (rxp.slots A 0 N) (rxp.slots B 0 N)))

(define rxp.slots
  _ I N -> [] where (>= I N)
  V I N -> [(<-address V I) | (rxp.slots V (+ I 1) N)])

(rxp.check-prop "PikeVM with its prefilter agrees with PikeVM without it"
  (prop.check-seed "pike prefilter" 8104 150
    (prop.tuple [(rxp.sre-gen 2 true) (prop.list-of-length 6 (rxp.input-gen))])
    (/. Case
      (let Pat (nth 1 Case)
           Inputs (nth 2 Case)
           R (regex.sre Pat)
           Nfa (regex.t.nfa R)
           Kind (regex.t.prefilter-kind R)
           Byte (regex.t.prefilter-byte R)
           Class (regex.t.prefilter-class R)
        (rxp.all?
          (/. S (let Len (shen-jit.bytes-length S)
                  (and (= (regex.pike-run Nfa S 0 Len 0 false false false Kind Byte Class none)
                          (regex.pike-run Nfa S 0 Len 0 false false false 0 0 "" none))
                       (rxp.same-slots? (regex.pike-run Nfa S 0 Len 0 false false true Kind Byte Class none)
                                        (regex.pike-run Nfa S 0 Len 0 false false true 0 0 "" none)
                                        (* 2 (regex.capture-count R))))))
          Inputs)))))

\\ ---------------------------------------------------------------------------
\\ Property 5: find-all, which keeps the states its searches had past their matches where they can read
\\ on (find-all-past), finds what find-from finds a match at a time, over inputs long enough for a
\\ search to read far past its match, and patterns that do: two alternatives that read on, each to an
\\ end of its own, then one that matches sooner, as (?:a.*z|b.*b|a) does, with an assertion at times,
\\ which the PikeVM runs. With one alternative that reads on, searches come to a position in the same
\\ states, and a memo that took any states kept there for the same would pass. Last, patterns whose
\\ alternatives read on in pairs and threes of bytes, to a space and to a newline: a search reads
\\ further than the one before, and the memo grows keeping what it holds, where a state at the wrong
\\ position matches again.

(define rxp.find-each
  R V Pos Len ->
    (if (> Pos Len)
        []
        (let Hit (regex.find-from R V Pos)
          (if (empty? Hit)
              []
              (let Span (hd Hit)
                   S (fst Span)
                   E (snd Span)
                [Span | (rxp.find-each R V (if (= S E) (+ E 1) E) Len)])))))

(define rxp.long-input-gen
  -> (prop.map (fn rxp.join)
       (prop.list 60 (rxp.elements ["a" "b" "z" "ab" "aaaaaaaa" "bbbbbbbb" " " "c#10;"]))))

(define rxp.reads-on-gen
  -> (prop.map (/. Ps [or [seq (nth 1 Ps) [* (nth 2 Ps)] "z" (nth 5 Ps)]
                          [seq (nth 3 Ps) [* (nth 2 Ps)] "b" (nth 5 Ps)]
                          (nth 4 Ps)])
       (prop.tuple [(rxp.sre-gen 1 true) (rxp.sre-gen 1 true) (rxp.sre-gen 1 true)
                    (rxp.sre-gen 1 true) (rxp.elements ["" wb nwb])])))

(define rxp.phased-gen
  -> (rxp.elements
       [[or [seq "a" [* [seq [not [set " "]] [not [set " "]]]] "z"]
            [seq "b" [* [seq [not [set "c#10;"]] [not [set "c#10;"]] [not [set "c#10;"]]]] "z"]
            "a" "b"]
        [or [seq "a" [* [seq [not [set " "]] [not [set " "]]]] "z" wb]
            [seq "b" [* [seq [not [set "c#10;"]] [not [set "c#10;"]] [not [set "c#10;"]]]] "z" nwb]
            "a" "b"]]))

(rxp.check-prop "find-all agrees with find-from a match at a time"
  (prop.check-seed "find-all" 8105 200
    (prop.tuple [(prop.one-of [(rxp.sre-gen 2 true) (rxp.reads-on-gen) (rxp.phased-gen)])
                 (prop.list-of-length 4 (rxp.long-input-gen))])
    (/. Case
      (let R (regex.sre (nth 1 Case))
        (rxp.all?
          (/. S (let V (buffer.from-string S)
                  (= (regex.find-all R V 100000) (rxp.find-each R V 0 (buffer.length V)))))
          (nth 2 Case))))))

(output "~A passed, ~A failed (regex prop)~%" (value rxp.*passed*) (value rxp.*failed*))
