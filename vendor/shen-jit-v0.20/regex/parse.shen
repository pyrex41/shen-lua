\\ RE2-style regular expression string parser -> canonical SRE IR.
\\ Part of module regex (lib/regex.shenmod).

(shen.x.namespace regex
  (use bytes)
  (use shen-jit)
  (externals [? *? +? ?? alnum alpha any any-byte ascii blank bol bos cap cntrl digit empty eol
              eos lower nocase not nwb or print punct range repeat repeat? seq set space upper wb
              word xdigit none])
  (export parse)

\\ Parser state is [Bytes Pos End Flags], where Flags is [CaseInsensitive DotAll Multiline].
(define p-at
  B Pos End -> (if (< Pos End) (shen-jit.u8 B Pos) -1))

(define parse
  S -> (if (string? S)
           (let B (shen-jit.string->bytes S)
                End (shen-jit.bytes-length B)
                R (parse-alt B 0 End [false false false])
                Expr (nth 1 R)
                Pos (nth 2 R)
             (if (= Pos End)
                 Expr
                 (error "regex: unexpected '~A' at byte ~A" (shen-jit.bytes->string B Pos 1) Pos)))
           (error "regex: expected string pattern, got ~S" S)))

(define parse-alt
  B Pos End Flags -> (let R (parse-seq B Pos End Flags)
                       (parse-alt-more B (nth 2 R) End (nth 3 R) [(nth 1 R)])))

(define parse-alt-more
  B Pos End Flags Acc ->
    (if (= (p-at B Pos End) 124) \\ '|'
        (let R (parse-seq B (+ Pos 1) End Flags)
          (parse-alt-more B (nth 2 R) End (nth 3 R) [(nth 1 R) | Acc]))
        (let Rev (reverse Acc)
          [(if (empty? (tl Rev)) (hd Rev) [or | Rev]) Pos Flags])))

(define parse-seq
  B Pos End Flags -> (parse-seq-h B Pos End Flags []))

(define parse-seq-h
  B Pos End Flags Acc ->
    (let C (p-at B Pos End)
      (if (or (= C -1) (= C 124) (= C 41)) \\ EOF, '|', ')'
          (let Rev (reverse Acc)
            [(cases (empty? Rev) empty
                    (empty? (tl Rev)) (hd Rev)
                    true [seq | Rev])
             Pos Flags])
          (let R (parse-item B Pos End Flags)
               Item (nth 1 R)
               NextPos (nth 2 R)
               NextFlags (nth 3 R)
            (if (= Item flag-only)
                (parse-seq-h B NextPos End NextFlags Acc)
                (parse-seq-h B NextPos End NextFlags [Item | Acc]))))))

(define parse-item
  B Pos End Flags ->
    (let R (parse-atom B Pos End Flags)
         Atom (nth 1 R)
         NextPos (nth 2 R)
         NextFlags (nth 3 R)
      (if (= Atom flag-only)
          R
          (parse-quant B NextPos End NextFlags Atom))))

(define quantifiable?
  bos -> false
  eos -> false
  bol -> false
  eol -> false
  wb  -> false
  nwb -> false
  _   -> true)

(define parse-quant
  B Pos End Flags Atom ->
    (let C (p-at B Pos End)
      (cases (= C 42) (parse-quant-lazy B (+ Pos 1) End Flags Atom 0 none) \\ '*'
             (= C 43) (parse-quant-lazy B (+ Pos 1) End Flags Atom 1 none) \\ '+'
             (= C 63) (parse-quant-lazy B (+ Pos 1) End Flags Atom 0 1)    \\ '?'
             (= C 123) (parse-brace-quant B (+ Pos 1) End Flags Atom)     \\ '{'
             true [Atom Pos Flags])))

(define parse-quant-lazy
  B Pos End Flags Atom Min Max ->
    (do (if (quantifiable? Atom) true (error "regex: cannot repeat anchor at byte ~A" (- Pos 1)))
        (let Lazy (= (p-at B Pos End) 63)
             NextPos (if Lazy (+ Pos 1) Pos)
             Q (make-quant Min Max (not Lazy) Atom)
          (if (or (= (p-at B NextPos End) 42) (= (p-at B NextPos End) 43)
                  (= (p-at B NextPos End) 63) (= (p-at B NextPos End) 123))
              (error "regex: nested quantifier without grouping at byte ~A" NextPos)
              [Q NextPos Flags]))))

(define make-quant
  0 none true  P -> [* P]
  1 none true  P -> [+ P]
  0 1    true  P -> [? P]
  0 none false P -> [*? P]
  1 none false P -> [+? P]
  0 1    false P -> [?? P]
  M N    true  P -> [repeat M N P]
  M N    false P -> [repeat? M N P])

(define parse-brace-quant
  B Pos End Flags Atom ->
    (let R1 (parse-uint B Pos End 0 0)
         Min (nth 1 R1)
         P1 (nth 2 R1)
         Digits1 (nth 3 R1)
      (if (= Digits1 0)
          (error "regex: expected repeat count at byte ~A" Pos)
          (let C (p-at B P1 End)
            (cases (= C 125) (parse-quant-lazy B (+ P1 1) End Flags Atom Min Min) \\ '{m}'
                   (= C 44)  (let P2 (+ P1 1)                                     \\ '{m,...}'
                               (if (= (p-at B P2 End) 125)
                                   (parse-quant-lazy B (+ P2 1) End Flags Atom Min none)
                                   (let R2 (parse-uint B P2 End 0 0)
                                        Max (nth 1 R2)
                                        P3 (nth 2 R2)
                                        Digits2 (nth 3 R2)
                                     (if (and (> Digits2 0) (= (p-at B P3 End) 125))
                                         (if (<= Min Max)
                                             (parse-quant-lazy B (+ P3 1) End Flags Atom Min Max)
                                             (error "regex: repeat min ~A > max ~A" Min Max))
                                         (error "regex: malformed repeat quantifier at byte ~A" Pos)))))
                   true (error "regex: malformed repeat quantifier at byte ~A" Pos))))))

(define parse-uint
  B Pos End Acc Count ->
    (let C (p-at B Pos End)
      (if (and (>= C 48) (<= C 57))
          (if (> Acc 100000)
              (error "regex: repeat count too large at byte ~A" Pos)
              (parse-uint B (+ Pos 1) End (+ (* Acc 10) (- C 48)) (+ Count 1)))
          [Acc Pos Count])))

(define parse-atom
  B Pos End Flags ->
    (let C (p-at B Pos End)
         CI (nth 1 Flags)
         DotAll (nth 2 Flags)
         Multi (nth 3 Flags)
      (cases (= C 40)  (parse-group B (+ Pos 1) End Flags)                             \\ '('
             (= C 91)  (parse-char-class B (+ Pos 1) End Flags)                        \\ '['
             (= C 92)  (parse-escape B (+ Pos 1) End Flags)                            \\ '\'
             (= C 46)  [(if DotAll any-byte any) (+ Pos 1) Flags]                      \\ '.'
             (= C 94)  [(if Multi bol bos) (+ Pos 1) Flags]                            \\ '^'
             (= C 36)  [(if Multi eol eos) (+ Pos 1) Flags]                            \\ '$'
             (or (= C 42) (= C 43) (= C 63) (= C 123))
               (error "regex: nothing to repeat at byte ~A" Pos)
             true      [(if CI [nocase C] C) (+ Pos 1) Flags])))

(define parse-group
  B Pos End Flags ->
    (if (= (p-at B Pos End) 63) \\ '(?...'
        (parse-group-ext B (+ Pos 1) End Flags)
        (let R (parse-alt B Pos End Flags)
             Inner (nth 1 R)
             P1 (nth 2 R)
          (if (= (p-at B P1 End) 41)
              [[cap Inner] (+ P1 1) Flags]
              (error "regex: unclosed '(' at byte ~A" (- Pos 1))))))

(define parse-group-ext
  B Pos End Flags ->
    (if (= (p-at B Pos End) 58) \\ '(?:'
        (let R (parse-alt B (+ Pos 1) End Flags)
             Inner (nth 1 R)
             P1 (nth 2 R)
          (if (= (p-at B P1 End) 41)
              [Inner (+ P1 1) Flags]
              (error "regex: unclosed '(?:' at byte ~A" (- Pos 2))))
        (parse-flag-group B Pos End Flags Flags true)))

(define parse-flag-group
  B Pos End Outer Flags Adding ->
    (let C (p-at B Pos End)
         CI (nth 1 Flags)
         DotAll (nth 2 Flags)
         Multi (nth 3 Flags)
      (cases (= C 105) (parse-flag-group B (+ Pos 1) End Outer [Adding DotAll Multi] Adding) \\ 'i'
             (= C 115) (parse-flag-group B (+ Pos 1) End Outer [CI Adding Multi] Adding)     \\ 's'
             (= C 109) (parse-flag-group B (+ Pos 1) End Outer [CI DotAll Adding] Adding)    \\ 'm'
             (= C 45)  (if Adding
                           (parse-flag-group B (+ Pos 1) End Outer Flags false)
                           (error "regex: duplicate '-' in flags at byte ~A" Pos))
             (= C 41)  [flag-only (+ Pos 1) Flags]
             (= C 58)  (let R (parse-alt B (+ Pos 1) End Flags)
                            Inner (nth 1 R)
                            P1 (nth 2 R)
                         (if (= (p-at B P1 End) 41)
                             [Inner (+ P1 1) Outer]
                             (error "regex: unclosed flag group at byte ~A" Pos)))
             true      (error "regex: unsupported group syntax '(?~A' at byte ~A"
                         (if (< Pos End) (shen-jit.bytes->string B Pos 1) "") Pos))))

(define parse-escape
  B Pos End Flags ->
    (let C (p-at B Pos End)
         CI (nth 1 Flags)
      (if (= C -1)
          (error "regex: trailing backslash at end of pattern")
          (parse-escape-byte C B (+ Pos 1) End Flags CI))))

(define parse-escape-byte
  100 _ P _ F _  -> [digit P F]                 \\ \d
  68  _ P _ F _  -> [[not digit] P F]           \\ \D
  119 _ P _ F _  -> [word P F]                  \\ \w
  87  _ P _ F _  -> [[not word] P F]            \\ \W
  115 _ P _ F _  -> [space P F]                 \\ \s
  83  _ P _ F _  -> [[not space] P F]           \\ \S
  65  _ P _ F _  -> [bos P F]                   \\ \A
  122 _ P _ F _  -> [eos P F]                   \\ \z
  98  _ P _ F _  -> [wb P F]                    \\ \b
  66  _ P _ F _  -> [nwb P F]                   \\ \B
  110 _ P _ F _  -> [10 P F]                    \\ \n
  114 _ P _ F _  -> [13 P F]                    \\ \r
  116 _ P _ F _  -> [9 P F]                     \\ \t
  102 _ P _ F _  -> [12 P F]                    \\ \f
  118 _ P _ F _  -> [11 P F]                    \\ \v
  97  _ P _ F _  -> [7 P F]                     \\ \a
  48  _ P _ F _  -> [0 P F]                     \\ \0
  120 B P E F CI -> (let R (parse-hex-byte B P E)
                         Val (nth 1 R)
                      [(if CI [nocase Val] Val) (nth 2 R) F])
  C   _ P _ F _  -> (cases (and (>= C 49) (<= C 57)) (error "regex: backreferences are not supported")
                           (reserved-escape? C) (unsupported-escape C (- P 2))
                           true [C P F]))

\\ An escaped letter or digit that is not one of the escapes above is an error, as in RE2,
\\ rather than the byte itself: \Z, \p or \e would otherwise match Z, p or e.
(define reserved-escape?
  C -> (or (and (>= C 48) (<= C 57)) (and (>= C 65) (<= C 90)) (and (>= C 97) (<= C 122))))

(define unsupported-escape
  C Pos -> (error "regex: unsupported escape '\~A' at byte ~A" (n->string C) Pos))

(define parse-hex-byte
  B Pos End -> (if (> (+ Pos 2) End)
                   (error "regex: incomplete \x escape at byte ~A" Pos)
                   (let Byte (bytes.unhex! (shen-jit.bytes 1) 0 B Pos (+ Pos 2))
                     (if (empty? Byte)
                         (error "regex: invalid \x hex digits at byte ~A" Pos)
                         [(shen-jit.u8 Byte 0) (+ Pos 2)]))))

\\ Character class '[...]' parsing directly into an SRE [set ...] / [not [set ...]].
(define parse-char-class
  B Pos End Flags ->
    (let Neg (= (p-at B Pos End) 94) \\ '^'
         P1 (if Neg (+ Pos 1) Pos)
         CI (nth 1 Flags)
         R (parse-cc-items B P1 End true [])
         Items (nth 1 R)
         P2 (nth 2 R)
         Expr (if Neg [not [set | Items]] [set | Items])
      [(if CI [nocase Expr] Expr) P2 Flags]))

(define parse-cc-items
  B Pos End First Acc ->
    (let C (p-at B Pos End)
      (cases (= C -1) (error "regex: unclosed '['")
             (and (= C 93) (not First)) [(reverse Acc) (+ Pos 1)]
             true (let R1 (parse-cc-atom B Pos End)
                       Kind1 (nth 1 R1)
                       Val1 (nth 2 R1)
                       P1 (nth 3 R1)
                    (if (and (= Kind1 byte)
                             (= (p-at B P1 End) 45)       \\ '-'
                             (not (= (p-at B (+ P1 1) End) 93)) \\ not ']'
                             (< (+ P1 1) End))
                        (let R2 (parse-cc-atom B (+ P1 1) End)
                             Kind2 (nth 1 R2)
                             Val2 (nth 2 R2)
                             P2 (nth 3 R2)
                          (if (and (= Kind2 byte) (<= Val1 Val2))
                              (parse-cc-items B P2 End false [[range Val1 Val2] | Acc])
                              (error "regex: invalid range in character class at byte ~A" P1)))
                        (parse-cc-items B P1 End false [Val1 | Acc]))))))

(define parse-cc-atom
  B Pos End ->
    (let C (p-at B Pos End)
      (cases (= C 92) (parse-cc-escape B (+ Pos 1) End)                                \\ '\'
             (and (= C 91) (= (p-at B (+ Pos 1) End) 58)) (parse-posix-class B Pos End) \\ '[:'
             true [byte C (+ Pos 1)])))

\\ [:name:] or [:^name:] inside a class. A '[' that opens no such name is the byte itself.
(define parse-posix-class
  B Pos End ->
    (let Neg (= (p-at B (+ Pos 2) End) 94)
         NameStart (if Neg (+ Pos 3) (+ Pos 2))
         NameEnd (posix-name-end B NameStart End)
      (if (and (= (p-at B NameEnd End) 58) (= (p-at B (+ NameEnd 1) End) 93))
          (let Name (shen-jit.bytes->string B NameStart (- NameEnd NameStart))
               Cls (posix-class Name)
            (if (= Cls none)
                (error "regex: unknown class '[:~A:]' at byte ~A" Name Pos)
                [cls (if Neg [not Cls] Cls) (+ NameEnd 2)]))
          [byte 91 (+ Pos 1)])))

(define posix-name-end
  B I End -> (let C (p-at B I End)
               (if (and (>= C 97) (<= C 122)) (posix-name-end B (+ I 1) End) I)))

(define posix-class
  "alnum" -> alnum
  "alpha" -> alpha
  "ascii" -> ascii
  "blank" -> blank
  "cntrl" -> cntrl
  "digit" -> digit
  "graph" -> [range 33 126]
  "lower" -> lower
  "print" -> print
  "punct" -> punct
  "space" -> space
  "upper" -> upper
  "word" -> word
  "xdigit" -> xdigit
  _ -> none)

(define parse-cc-escape
  B Pos End ->
    (let C (p-at B Pos End)
      (if (= C -1)
          (error "regex: trailing backslash inside '['")
          (parse-cc-escape-byte C B (+ Pos 1) End))))

(define parse-cc-escape-byte
  100 _ P _ -> [cls digit P]
  68  _ P _ -> [cls [not digit] P]
  119 _ P _ -> [cls word P]
  87  _ P _ -> [cls [not word] P]
  115 _ P _ -> [cls space P]
  83  _ P _ -> [cls [not space] P]
  110 _ P _ -> [byte 10 P]
  114 _ P _ -> [byte 13 P]
  116 _ P _ -> [byte 9 P]
  102 _ P _ -> [byte 12 P]
  118 _ P _ -> [byte 11 P]
  97  _ P _ -> [byte 7 P]
  48  _ P _ -> [byte 0 P]
  120 B P E -> (let R (parse-hex-byte B P E) [byte (nth 1 R) (nth 2 R)])
  C   _ P _ -> (if (reserved-escape? C) (unsupported-escape C (- P 2)) [byte C P]))

)
