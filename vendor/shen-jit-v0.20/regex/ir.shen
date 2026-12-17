\\ Regular expression IR, byte-set helpers, SRE validation/normalization, and typed constructors.
\\ Part of module regex (lib/regex.shenmod).

(shen.x.namespace regex
  (use shen-jit)
  (use buffer)
  (use bytes)
  (use option)
  (shadow compile)
  (externals [? *? +? ?? alnum alpha any any-byte ascii blank bol bos cap cntrl digit empty
              eol eos fail lit lower nocase nonl not nwb or print punct range repeat repeat?
              seq set space upper utf8-char wb word xdigit none])
  (export regex.lit => lit byte empty-pat
          regex.any => any regex.any-byte => any-byte regex.utf8-char => utf8-char
          regex.bos => bos regex.eos => eos regex.bol => bol regex.eol => eol
          regex.wb => wb regex.nwb => nwb
          regex.digit => digit regex.alpha => alpha regex.alnum => alnum
          regex.lower => lower regex.upper => upper regex.space => space
          regex.blank => blank regex.xdigit => xdigit regex.word => word
          regex.ascii => ascii regex.print => print regex.punct => punct
          regex.cntrl => cntrl regex.nonl => nonl
          regex.seq => seq alt star plus opt lazy-star lazy-plus lazy-opt
          repeat-pat lazy-repeat-pat regex.cap => cap regex.nocase => nocase
          range-pat byte-set not-byte-set)

\\ ---------------------------------------------------------------------------
\\ 256-bit byte sets stored as 32-byte shen-jit.bytes.

(define bs-empty
  -> (shen-jit.bytes 32))

(define bs-copy
  B -> (shen-jit.copy-bytes (shen-jit.bytes 32) 0 B 0 32))

(define bs-has?
  B Byte -> (= 1 (shen-jit.bit-and 1
                   (shen-jit.shift-right (shen-jit.u8 B (shen-jit.shift-right Byte 3))
                                         (shen-jit.bit-and Byte 7)))))

(define bs-add!
  B Byte -> (let At (shen-jit.shift-right Byte 3)
                 Bit (shen-jit.shift-left 1 (shen-jit.bit-and Byte 7))
              (shen-jit.u8! B At (shen-jit.bit-or (shen-jit.u8 B At) Bit))))

(define bs-add-range!
  B Lo Hi -> B where (> Lo Hi)
  B Lo Hi -> (do (bs-add! B Lo) (bs-add-range! B (+ Lo 1) Hi)))

(define bs-add-string!
  B S -> (let Raw (shen-jit.string->bytes S)
           (bs-add-raw! B Raw 0 (shen-jit.bytes-length Raw))))

(define bs-add-raw!
  B _ I N -> B where (>= I N)
  B Raw I N -> (do (bs-add! B (shen-jit.u8 Raw I)) (bs-add-raw! B Raw (+ I 1) N)))

(define bs-union!
  Dst Src -> (bs-union-h Dst Src 0))

(define bs-union-h
  Dst _ 32 -> Dst
  Dst Src I -> (do (shen-jit.u8! Dst I (shen-jit.bit-or (shen-jit.u8 Dst I) (shen-jit.u8 Src I)))
                   (bs-union-h Dst Src (+ I 1))))

(define bs-invert
  B -> (bs-invert-h B (shen-jit.bytes 32) 0))

(define bs-invert-h
  _ Out 32 -> Out
  B Out I -> (do (shen-jit.u8! Out I (- 255 (shen-jit.u8 B I)))
                 (bs-invert-h B Out (+ I 1))))

(define bs-equal?
  A B -> (bs-equal-h A B 0))

(define bs-equal-h
  _ _ 32 -> true
  A B I -> (if (= (shen-jit.u8 A I) (shen-jit.u8 B I))
               (bs-equal-h A B (+ I 1))
               false))

(define bs-fold-ascii-case
  B -> (bs-fold-case-h (bs-copy B) 65))

(define bs-fold-case-h
  Out 91 -> Out
  Out C -> (let Up (bs-has? Out C)
                Lo (bs-has? Out (+ C 32))
                _ (if (or Up Lo) (do (bs-add! Out C) (bs-add! Out (+ C 32))) skip)
             (bs-fold-case-h Out (+ C 1))))

(define bs-count
  B -> (bs-count-h B 0 0))

(define bs-count-h
  _ 256 Acc -> Acc
  B I Acc -> (bs-count-h B (+ I 1) (if (bs-has? B I) (+ Acc 1) Acc)))

(define bs-single
  B -> (bs-single-h B 0 -1))

(define bs-single-h
  _ 256 Found -> Found
  B I Found -> (if (bs-has? B I)
                   (if (= Found -1) (bs-single-h B (+ I 1) I) -2)
                   (bs-single-h B (+ I 1) Found)))

(define bs-to-ranges
  B -> (bs-to-ranges-h B 0 -1 []))

(define bs-to-ranges-h
  _ 256 Start Acc -> (reverse (if (= Start -1) Acc [[Start 255] | Acc]))
  B I Start Acc -> (if (bs-has? B I)
                       (bs-to-ranges-h B (+ I 1) (if (= Start -1) I Start) Acc)
                       (if (= Start -1)
                           (bs-to-ranges-h B (+ I 1) -1 Acc)
                           (bs-to-ranges-h B (+ I 1) -1 [[Start (- I 1)] | Acc]))))

\\ Convert a 32-byte bitset to a 96-byte bytes.class table for SIMD bytes.span.
(define bs->bytes-class
  B -> (bytes.class (bs-to-ranges B)))

(define bs-single-byte
  Byte -> (bs-add! (bs-empty) Byte))

(define bs-range
  Lo Hi -> (if (and (shen-jit.fixnum? Lo) (shen-jit.fixnum? Hi)
                    (>= Lo 0) (<= Lo Hi) (<= Hi 255))
               (bs-add-range! (bs-empty) Lo Hi)
               (error "regex: invalid byte range ~S..~S" Lo Hi)))

\\ ---------------------------------------------------------------------------
\\ Named ASCII byte classes.

(define named-class-bs
  digit    -> (bs-range 48 57)
  lower    -> (bs-range 97 122)
  upper    -> (bs-range 65 90)
  alpha    -> (bs-union! (bs-range 65 90) (bs-range 97 122))
  alnum    -> (bs-union! (bs-union! (bs-range 48 57) (bs-range 65 90)) (bs-range 97 122))
  word     -> (bs-add! (named-class-bs alnum) 95)
  xdigit   -> (bs-union! (bs-union! (bs-range 48 57) (bs-range 65 70)) (bs-range 97 102))
  space    -> (bs-add! (bs-add-range! (bs-empty) 9 13) 32)
  blank    -> (bs-add! (bs-add! (bs-empty) 9) 32)
  ascii    -> (bs-range 0 127)
  print    -> (bs-range 32 126)
  cntrl    -> (bs-add! (bs-range 0 31) 127)
  punct    -> (bs-union! (bs-union! (bs-range 33 47) (bs-range 58 64))
                         (bs-union! (bs-range 91 96) (bs-range 123 126)))
  nonl     -> (bs-invert (bs-single-byte 10))
  any      -> (bs-invert (bs-single-byte 10))
  any-byte -> (bs-range 0 255)
  _        -> none)

(define word-byte?
  B -> (or (and (>= B 48) (<= B 57))
           (and (>= B 65) (<= B 90))
           (and (>= B 97) (<= B 122))
           (= B 95)))

\\ Valid 1-4 byte UTF-8 scalar value automaton (RFC 3629, excluding surrogates and > U+10FFFF).
(define utf8-char-ir
  -> [ir-or
       [[ir-class (bs-range 0 127)]
        [ir-seq [[ir-class (bs-range 194 223)] [ir-class (bs-range 128 191)]]]
        [ir-seq [[ir-byte 224] [ir-class (bs-range 160 191)] [ir-class (bs-range 128 191)]]]
        [ir-seq [[ir-class (bs-union! (bs-range 225 236) (bs-range 238 239))]
                 [ir-class (bs-range 128 191)] [ir-class (bs-range 128 191)]]]
        [ir-seq [[ir-byte 237] [ir-class (bs-range 128 159)] [ir-class (bs-range 128 191)]]]
        [ir-seq [[ir-byte 240] [ir-class (bs-range 144 191)]
                 [ir-class (bs-range 128 191)] [ir-class (bs-range 128 191)]]]
        [ir-seq [[ir-class (bs-range 241 243)]
                 [ir-class (bs-range 128 191)] [ir-class (bs-range 128 191)] [ir-class (bs-range 128 191)]]]
        [ir-seq [[ir-byte 244] [ir-class (bs-range 128 143)]
                 [ir-class (bs-range 128 191)] [ir-class (bs-range 128 191)]]]]])

\\ ---------------------------------------------------------------------------
\\ SRE -> internal normalized IR:
\\   [ir-empty]
\\   [ir-fail]
\\   [ir-byte B]
\\   [ir-class Bitset32]
\\   [ir-assert Kind]          (Kind: bos | eos | bol | eol | wb | nwb)
\\   [ir-seq [P1 P2 ...]]
\\   [ir-or  [P1 P2 ...]]
\\   [ir-rep Min Max Greedy P] (Max is fixnum or none)
\\   [ir-cap P]

(define byte-bound
  X -> X where (and (shen-jit.fixnum? X) (>= X 0) (<= X 255))
  S -> (let Raw (shen-jit.string->bytes S)
         (if (= (shen-jit.bytes-length Raw) 1)
             (shen-jit.u8 Raw 0)
             (error "regex: range bound ~S must be a byte 0..255 or 1-byte string" S)))
       where (string? S)
  X -> (error "regex: invalid range bound ~S" X))

\\ A byte class as a set. Under Fold each leaf takes both cases before a [not ...] inverts it,
\\ so (?i)[^a] leaves out both a and A.
(define sre->class-bs
  [not C] Fold -> (bs-invert (sre->class-bs C Fold))
  [range Lo Hi] Fold -> (fold-bs Fold (bs-range (byte-bound Lo) (byte-bound Hi)))
  [set | Items] Fold -> (sre-set-items (bs-empty) Items Fold)
  [or | Items] Fold -> (sre-set-items (bs-empty) Items Fold)
  B Fold -> (fold-bs Fold (bs-single-byte B)) where (and (shen-jit.fixnum? B) (>= B 0) (<= B 255))
  S Fold -> (fold-bs Fold (bs-add-string! (bs-empty) S)) where (string? S)
  Name Fold -> (let C (named-class-bs Name)
                 (if (= C none) (error "regex: unknown character class ~S" Name) (fold-bs Fold C)))
               where (symbol? Name)
  Other _ -> (error "regex: ~S is not a byte class expression" Other))

(define sre-set-items
  Acc [] _ -> Acc
  Acc [Item | Rest] Fold -> (sre-set-items (bs-union! Acc (sre->class-bs Item Fold)) Rest Fold))

(define fold-bs
  true B -> (bs-fold-ascii-case B)
  false B -> B)

(define string->ir
  S Fold -> (let Raw (shen-jit.string->bytes S)
                 N (shen-jit.bytes-length Raw)
              (cases (= N 0) [ir-empty]
                     (= N 1) (byte->ir (shen-jit.u8 Raw 0) Fold)
                     true    [ir-seq (string-bytes->ir Raw 0 N Fold)])))

(define string-bytes->ir
  _ I N _ -> [] where (>= I N)
  Raw I N Fold -> [(byte->ir (shen-jit.u8 Raw I) Fold) | (string-bytes->ir Raw (+ I 1) N Fold)])

(define byte->ir
  B true -> (if (or (and (>= B 65) (<= B 90)) (and (>= B 97) (<= B 122)))
                [ir-class (bs-fold-ascii-case (bs-single-byte B))]
                [ir-byte B])
  B false -> [ir-byte B])

(define class->ir
  Bs -> (let Single (bs-single Bs)
          (cases (= Single -1) [ir-fail]
                 (>= Single 0) [ir-byte Single]
                 true          [ir-class Bs])))

(define check-repeat-bounds
  Min none -> (if (and (shen-jit.fixnum? Min) (>= Min 0) (<= Min 1000))
                  true
                  (error "regex: invalid repeat minimum ~S" Min))
  Min Max -> (if (and (shen-jit.fixnum? Min) (shen-jit.fixnum? Max)
                      (>= Min 0) (<= Min Max) (<= Max 1000))
                 true
                 (error "regex: invalid repeat bounds ~S..~S" Min Max)))

(define sre->ir
  [ir-empty] _ -> [ir-empty]
  [ir-fail] _ -> [ir-fail]
  [ir-byte B] Fold -> (byte->ir B Fold)
  [ir-class Bs] Fold -> (class->ir (fold-bs Fold Bs))
  [ir-assert K] _ -> [ir-assert K]
  [ir-seq Ps] Fold -> (norm-seq (map (/. P (sre->ir P Fold)) Ps))
  [ir-or Ps] Fold -> (norm-or (map (/. P (sre->ir P Fold)) Ps))
  [ir-rep Min Max G P] Fold -> (do (check-repeat-bounds Min Max)
                                   [ir-rep Min Max G (sre->ir P Fold)])
  [ir-cap P] Fold -> [ir-cap (sre->ir P Fold)]
  empty _ -> [ir-empty]
  fail _ -> [ir-fail]
  bos _ -> [ir-assert bos]
  eos _ -> [ir-assert eos]
  bol _ -> [ir-assert bol]
  eol _ -> [ir-assert eol]
  wb _ -> [ir-assert wb]
  nwb _ -> [ir-assert nwb]
  utf8-char _ -> (utf8-char-ir)
  S Fold -> (string->ir S Fold) where (string? S)
  B Fold -> (byte->ir B Fold) where (and (shen-jit.fixnum? B) (>= B 0) (<= B 255))
  Name Fold -> (let C (named-class-bs Name)
                 (if (= C none) (error "regex: unknown SRE atom ~S" Name) (class->ir (fold-bs Fold C))))
               where (symbol? Name)
  [seq | Ps] Fold -> (norm-seq (map (/. P (sre->ir P Fold)) Ps))
  [or | Ps] Fold -> (norm-or (map (/. P (sre->ir P Fold)) Ps))
  [* P] Fold -> [ir-rep 0 none true (sre->ir P Fold)]
  [+ P] Fold -> [ir-rep 1 none true (sre->ir P Fold)]
  [? P] Fold -> [ir-rep 0 1 true (sre->ir P Fold)]
  [*? P] Fold -> [ir-rep 0 none false (sre->ir P Fold)]
  [+? P] Fold -> [ir-rep 1 none false (sre->ir P Fold)]
  [?? P] Fold -> [ir-rep 0 1 false (sre->ir P Fold)]
  [= N P] Fold -> (do (check-repeat-bounds N N) [ir-rep N N true (sre->ir P Fold)])
  [>= N P] Fold -> (do (check-repeat-bounds N none) [ir-rep N none true (sre->ir P Fold)])
  [repeat M N P] Fold -> (do (check-repeat-bounds M N) [ir-rep M N true (sre->ir P Fold)])
  [repeat? M N P] Fold -> (do (check-repeat-bounds M N) [ir-rep M N false (sre->ir P Fold)])
  [cap P] Fold -> [ir-cap (sre->ir P Fold)]
  [nocase P] _ -> (sre->ir P true)
  [set | Items] Fold -> (class->ir (sre->class-bs [set | Items] Fold))
  [range Lo Hi] Fold -> (class->ir (sre->class-bs [range Lo Hi] Fold))
  [not C] Fold -> (class->ir (sre->class-bs [not C] Fold))
  Other _ -> (error "regex: invalid SRE expression ~S" Other))

\\ A sequence that cannot match becomes [ir-fail] unless it holds a group: dropped, its groups
\\ would no longer count, and those after it would take their numbers.
(define norm-seq
  Ps -> (let Flat (flatten-seq Ps)
          (cases (empty? Flat) [ir-empty]
                 (and (has-fail? Flat) (not (ir-caps? Flat))) [ir-fail]
                 (empty? (tl Flat)) (hd Flat)
                 true [ir-seq Flat])))

(define flatten-seq
  [] -> []
  [[ir-empty] | Rest] -> (flatten-seq Rest)
  [[ir-seq Sub] | Rest] -> (append Sub (flatten-seq Rest))
  [P | Rest] -> [P | (flatten-seq Rest)])

(define has-fail?
  [] -> false
  [[ir-fail] | _] -> true
  [_ | Rest] -> (has-fail? Rest))

(define ir-caps?
  [] -> false
  [P | Ps] -> (or (ir-cap? P) (ir-caps? Ps)))

(define ir-cap?
  [ir-cap _] -> true
  [ir-seq Ps] -> (ir-caps? Ps)
  [ir-or Ps] -> (ir-caps? Ps)
  [ir-rep _ _ _ P] -> (ir-cap? P)
  _ -> false)

(define norm-or
  Ps -> (let Flat (flatten-or Ps)
          (cases (empty? Flat) [ir-fail]
                 (empty? (tl Flat)) (hd Flat)
                 true [ir-or Flat])))

(define flatten-or
  [] -> []
  [[ir-fail] | Rest] -> (flatten-or Rest)
  [[ir-or Sub] | Rest] -> (append Sub (flatten-or Rest))
  [P | Rest] -> [P | (flatten-or Rest)])

\\ ---------------------------------------------------------------------------
\\ Thin typed pattern constructors (for (tc +) clients).

(define regex.lit S -> S)
(define byte B -> B)
(define empty-pat -> empty)
(define regex.any -> any)
(define regex.any-byte -> any-byte)
(define regex.utf8-char -> utf8-char)
(define regex.bos -> bos)
(define regex.eos -> eos)
(define regex.bol -> bol)
(define regex.eol -> eol)
(define regex.wb -> wb)
(define regex.nwb -> nwb)
(define regex.digit -> digit)
(define regex.alpha -> alpha)
(define regex.alnum -> alnum)
(define regex.lower -> lower)
(define regex.upper -> upper)
(define regex.space -> space)
(define regex.blank -> blank)
(define regex.xdigit -> xdigit)
(define regex.word -> word)
(define regex.ascii -> ascii)
(define regex.print -> print)
(define regex.punct -> punct)
(define regex.cntrl -> cntrl)
(define regex.nonl -> nonl)
(define regex.seq Ps -> [seq | Ps])
(define alt Ps -> [or | Ps])
(define star P -> [* P])
(define plus P -> [+ P])
(define opt P -> [? P])
(define lazy-star P -> [*? P])
(define lazy-plus P -> [+? P])
(define lazy-opt P -> [?? P])
(define repeat-pat Min Max P -> [repeat Min Max P])
(define lazy-repeat-pat Min Max P -> [repeat? Min Max P])
(define regex.cap P -> [cap P])
(define regex.nocase P -> [nocase P])
(define range-pat Lo Hi -> [range Lo Hi])
(define byte-set S -> [set S])
(define not-byte-set S -> [not [set S]])

)
