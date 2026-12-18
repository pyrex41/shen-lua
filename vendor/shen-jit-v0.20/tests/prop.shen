\\ Tests for lib/prop.shen and lib/prop/smt.shen:
\\   shen-jit eval -m prop -m prop/smt -l tests/prop.shen

(set prop-test.*passed* 0)
(set prop-test.*failed* 0)

(define prop-test.pass
  -> (set prop-test.*passed* (+ 1 (value prop-test.*passed*))))

(define prop-test.fail
  Name Got -> (do (output "FAIL ~A: ~S~%" Name Got)
                  (set prop-test.*failed* (+ 1 (value prop-test.*failed*)))))

(define prop-test.check
  Name Expected Actual -> (if (= Expected Actual) (prop-test.pass) (prop-test.fail Name [Expected Actual])))

(define prop-test.refused
  Name Thunk ->
    (let Got (trap-error (do (thaw Thunk) ok) (/. E error))
      (prop-test.check Name error Got)))

(define prop-test.sum
  [] -> 0
  [X | Xs] -> (+ X (prop-test.sum Xs)))

(define prop-test.all?
  _ [] -> true
  P [X | Xs] -> (and (P X) (prop-test.all? P Xs)))

(define prop-test.any?
  _ [] -> false
  P [X | Xs] -> (or (P X) (prop-test.any? P Xs)))

\\ ---------------------------------------------------------------------------
\\ Determinism and sampling.

(let A (prop.sample 123 20 (prop.fixnum))
     B (prop.sample 123 20 (prop.fixnum))
     C (prop.sample 124 20 (prop.fixnum))
  (do (prop-test.check "same seed same sample" A B)
      (prop-test.check "different seed differs" false (= A C))))

\\ Edge-value biasing: MIN_FIXNUM, MAX_FIXNUM, 0, -1 show up within 500 draws.
(let Samples (prop.sample 7 500 (prop.fixnum))
     Min (- -2305843009213693951 1)
     Max 2305843009213693951
  (do (prop-test.check "fixnum hits 0" true (element? 0 Samples))
      (prop-test.check "fixnum hits -1" true (element? -1 Samples))
      (prop-test.check "fixnum hits MAX_FIXNUM" true (element? Max Samples))
      (prop-test.check "fixnum hits MIN_FIXNUM" true (element? Min Samples))
      (prop-test.check "all fixnums valid" true (prop-test.all? (fn shen-jit.fixnum?) Samples))))

\\ fixnum-range: normal, singleton, negative, and full 62-bit wide span.
(let R1 (prop.check "range -5..5" 200 (prop.fixnum-range -5 5) (/. X (and (>= X -5) (<= X 5))))
     R2 (prop.check "range singleton" 50 (prop.fixnum-range 42 42) (/. X (= X 42)))
     Min (- -2305843009213693951 1)
     Max 2305843009213693951
     R3 (prop.check "range wide 62-bit" 200 (prop.fixnum-range Min Max) (/. X (shen-jit.fixnum? X)))
  (do (prop-test.check "range -5..5 passes" true (prop.passed? R1))
      (prop-test.check "range singleton passes" true (prop.passed? R2))
      (prop-test.check "range wide passes" true (prop.passed? R3))
      (prop-test.refused "invalid range" (freeze (prop.fixnum-range 10 5)))))

\\ Bool, byte, floats, bytes, views, strings, symbols.
(let RBool (prop.check "bool" 100 (prop.bool) (fn boolean?))
     RByte (prop.check "byte" 200 (prop.byte) (/. B (and (shen-jit.fixnum? B) (>= B 0) (<= B 255))))
     RFloat (prop.check "float" 200 (prop.float) (fn number?))
     RFin (prop.check "finite-float" 200 (prop.finite-float) (/. X (and (number? X) (= X X) (< X (+ 1e308 1e308)) (> X (- 0.0 (+ 1e308 1e308))))))
     RBytes (prop.check "bytes" 100 (prop.bytes 32) (/. B (and (shen-jit.bytes? B) (<= (shen-jit.bytes-length B) 32))))
     RView (prop.check "view" 100 (prop.view 32) (/. V (and (buffer.view? V) (<= (buffer.length V) 32))))
     Views (prop.sample 9 100 (prop.view 16))
     RAscii (prop.check "ascii" 100 (prop.ascii 24)
              (/. S (let B (shen-jit.string->bytes S) N (shen-jit.bytes-length B)
                      (and (<= N 24) (prop-test.all? (/. I (let C (shen-jit.u8 B I) (and (>= C 32) (<= C 126))))
                                                     (if (= N 0) [] [0 (- N 1)]))))))
     RStr (prop.check "string" 100 (prop.string 24) (fn string?))
     RSym (prop.check "symbol" 100 (prop.symbol) (fn symbol?))
  (do (prop-test.check "bool passes" true (prop.passed? RBool))
      (prop-test.check "byte passes" true (prop.passed? RByte))
      (prop-test.check "float passes" true (prop.passed? RFloat))
      (prop-test.check "finite-float passes" true (prop.passed? RFin))
      (prop-test.check "bytes passes" true (prop.passed? RBytes))
      (prop-test.check "view passes" true (prop.passed? RView))
      (prop-test.check "view produces empty" true (prop-test.any? (/. V (= (buffer.length V) 0)) Views))
      (prop-test.check "view produces sliced" true (prop-test.any? (/. V (> (buffer.view.start V) 0)) Views))
      (prop-test.check "ascii passes" true (prop.passed? RAscii))
      (prop-test.check "string passes" true (prop.passed? RStr))
      (prop-test.check "symbol passes" true (prop.passed? RSym))
      (prop-test.refused "negative max len" (freeze (prop.sample 1 1 (prop.bytes -1))))))

\\ Combinators: constant, one-of, frequency, map, bind, such-that, pair, tuple, list, vector, option.
(let RConst (prop.check "constant" 30 (prop.constant 99) (/. X (= X 99)))
     ROneOf (prop.check "one-of" 100 (prop.one-of [(prop.constant a) (prop.constant b) (prop.constant c)])
              (/. X (element? X [a b c])))
     RFreq (prop.check "frequency" 100 (prop.frequency [(@p 9 (prop.constant hot)) (@p 1 (prop.constant rare))])
              (/. X (element? X [hot rare])))
     RMap (prop.check "map" 100 (prop.map (/. X (* X 2)) (prop.fixnum-range 0 50))
              (/. X (= (shen-jit.remainder X 2) 0)))
     RBind (prop.check "bind" 100
              (prop.bind (prop.fixnum-range 0 20) (/. N (prop.pair (prop.constant N) (prop.list-of-length N (prop.byte)))))
              (/. P (= (fst P) (length (snd P)))))
     RFilter (prop.check "such-that" 100 (prop.such-that (/. X (= (shen-jit.remainder X 2) 0)) (prop.fixnum-range 0 100))
              (/. X (= (shen-jit.remainder X 2) 0)))
     RTuple (prop.check "tuple" 50 (prop.tuple [(prop.bool) (prop.fixnum-range 1 10) (prop.ascii 4)])
              (/. T (and (boolean? (nth 1 T)) (shen-jit.fixnum? (nth 2 T)) (string? (nth 3 T)))))
     RVec (prop.check "vector" 50 (prop.vector 10 (prop.byte))
              (/. V (<= (limit V) 10)))
     ROpt (prop.check "option" 100 (prop.option (prop.fixnum-range 1 5))
              (/. O (or (empty? O) (let V (hd O) (and (>= V 1) (<= V 5))))))
  (do (prop-test.check "constant passes" true (prop.passed? RConst))
      (prop-test.check "one-of passes" true (prop.passed? ROneOf))
      (prop-test.check "frequency passes" true (prop.passed? RFreq))
      (prop-test.check "map passes" true (prop.passed? RMap))
      (prop-test.check "bind passes" true (prop.passed? RBind))
      (prop-test.check "such-that passes" true (prop.passed? RFilter))
      (prop-test.check "tuple passes" true (prop.passed? RTuple))
      (prop-test.check "vector passes" true (prop.passed? RVec))
      (prop-test.check "option passes" true (prop.passed? ROpt))
      (prop-test.refused "empty one-of" (freeze (prop.one-of [])))
      (prop-test.refused "empty frequency" (freeze (prop.frequency [])))
      (prop-test.refused "zero frequency weight" (freeze (prop.frequency [(@p 0 (prop.bool))])))))

\\ ---------------------------------------------------------------------------
\\ Integrated choice-stream shrinking.

\\ 1. Scalar shrink to exact boundary.
(let R (prop.check-seed "shrink scalar" 1 200 (prop.fixnum-range 0 1000000) (/. X (< X 50)))
     R2 (prop.check-seed "shrink scalar" 1 200 (prop.fixnum-range 0 1000000) (/. X (< X 50)))
  (do (prop-test.check "scalar failed" true (prop.failed? R))
      (prop-test.check "scalar shrunk to 50" 50 (prop.shrunk R))
      (prop-test.check "scalar deterministic" (prop.original R) (prop.original R2))
      (prop-test.check "scalar no error" "" (prop.error-text R))))

\\ 2. List shrink to single minimal element.
(let R (prop.check-seed "shrink list sum" 1 200 (prop.list 20 (prop.fixnum-range 0 100)) (/. Xs (< (prop-test.sum Xs) 20)))
  (do (prop-test.check "list sum failed" true (prop.failed? R))
      (prop-test.check "list sum shrunk to (20)" [20] (prop.shrunk R))))

\\ 3. Palindrome shrinks to minimal 2-element counterexample (1 0).
(let R (prop.check-seed "shrink palindrome" 1 200 (prop.list 12 (prop.fixnum-range 0 10)) (/. Xs (= Xs (reverse Xs))))
  (do (prop-test.check "palindrome failed" true (prop.failed? R))
      (prop-test.check "palindrome shrunk to (1 0)" [1 0] (prop.shrunk R))))

\\ 4. Shrinking across such-that preserves the filter predicate.
(let Gen (prop.such-that (/. X (= (shen-jit.remainder X 2) 0)) (prop.fixnum-range 0 1000))
     R (prop.check-seed "shrink even >= 10" 3 200 Gen (/. X (< X 10)))
  (do (prop-test.check "such-that failed" true (prop.failed? R))
      (prop-test.check "such-that shrunk to 10" 10 (prop.shrunk R))))

\\ 5. Shrinking across monadic bind preserves the dependent invariant Lo <= Val and minimizes Val.
(let Gen (prop.bind (prop.fixnum-range 0 30) (/. Lo (prop.pair (prop.constant Lo) (prop.fixnum-range Lo 100))))
     R (prop.check-seed "shrink bind" 2 200 Gen (/. P (< (snd P) 15)))
  (do (prop-test.check "bind failed" true (prop.failed? R))
      (prop-test.check "bind shrunk snd to 15" 15 (snd (prop.shrunk R)))
      (prop-test.check "bind shrunk preserves Lo <= Val" true (<= (fst (prop.shrunk R)) (snd (prop.shrunk R))))))

\\ 6. Exception in predicate is treated as failure, shrunk, and error text captured.
(let R (prop.check-seed "shrink raising" 1 200 (prop.fixnum-range 0 500)
         (/. X (if (>= X 7) (error "boom at ~A" X) true)))
  (do (prop-test.check "raising failed" true (prop.failed? R))
      (prop-test.check "raising shrunk to 7" 7 (prop.shrunk R))
      (prop-test.check "raising error text" "boom at 7" (prop.error-text R))))

\\ 7. Planted edge bug at MAX_FIXNUM caught immediately by edge-biased prop.fixnum.
(let R (prop.check-seed "catches MAX_FIXNUM overflow" 1 400 (prop.fixnum)
         (/. X (if (>= X 0) (> (+ X 1) X) true)))
  (do (prop-test.check "MAX_FIXNUM bug caught" true (prop.failed? R))
      (prop-test.check "MAX_FIXNUM bug shrunk to MAX" 2305843009213693951 (prop.shrunk R))
      (prop-test.check "MAX_FIXNUM error" "integer overflow" (prop.error-text R))))

\\ 8. A candidate on which the generator raises is not the failure: the shrinker passes over it.
(let G (prop.map (/. X (if (and (>= X 2) (<= X 40)) (error "no value between 2 and 40") X))
                 (prop.fixnum-range 0 100000))
     R (prop.check "shrink past a generator error" 200 G (/. X (< X 50)))
  (do (prop-test.check "generator error: shrunk to 50" 50 (prop.shrunk R))
      (prop-test.check "generator error: no error text" "" (prop.error-text R))))

\\ 8b. A candidate the property discards is not the failure either, as in a trial.
(let R (prop.check "shrink past a discard" 200 (prop.fixnum-range 0 100000)
         (/. X (cases (< X 20) true
                      (<= X 40) (simple-error "prop:discard")
                      true false)))
  (do (prop-test.check "property discard: shrunk to 41" 41 (prop.shrunk R))
      (prop-test.check "property discard: no error text" "" (prop.error-text R))))

\\ 9. Floats are floats, -0.0 among them, though the reader gives the integer 2 for 2.0.
(let Xs (prop.sample 5 2000 (prop.float))
  (do (prop-test.check "float: no fixnums" true (prop-test.all? (/. X (not (shen-jit.fixnum? X))) Xs))
      (prop-test.check "float: -0.0 drawn" true (prop-test.any? (/. X (= (make-string "~A" X) "-0.0")) Xs))))

\\ 10. Large values are drawn, and one that takes too many draws is refused, not left out.
(let Lengths (map (fn shen-jit.bytes-length) (prop.sample 1 300 (prop.bytes 4000)))
  (do (prop-test.check "bytes 4000: some longer than 3000" true (prop-test.any? (/. N (> N 3000)) Lengths))
      (prop-test.refused "too many draws refused"
        (freeze (prop.check "huge" 3 (prop.list-of-length 70000 (prop.bool)) (/. X true))))))

\\ ---------------------------------------------------------------------------
\\ SMT-guided seeding (lib/prop/smt.shen).

(let Fs [[<= 0 start] [<= start end] [<= end len] [= [- end start] 12] [<= len 100]]
     Ms (prop.smt-models Fs [start end len] 1 8)
     ValidModel (/. M (let S (smt.integer M start)
                           E (smt.integer M end)
                           L (smt.integer M len)
                        (and (<= 0 S) (<= S E) (<= E L) (= (- E S) 12) (<= L 100))))
     R (prop.check "smt-gen satisfies precondition" 40 (prop.smt-gen Fs [start end len] 8) ValidModel)
     RBug (prop.check "smt-gen catches planted bug" 40 (prop.smt-gen Fs [start end len] 8)
            (/. M (= (smt.integer M start) 0)))
  (do (prop-test.check "smt-models count" 8 (length Ms))
      (prop-test.check "smt-models all valid" true (prop-test.all? ValidModel Ms))
      (prop-test.check "smt-gen check passes" true (prop.passed? R))
      (prop-test.check "smt-gen catches bug" true (prop.failed? RBug))
      (prop-test.check "unsat smt-models empty" [] (prop.smt-models [[< x 0] [> x 0]] [x] 1 5))
      (prop-test.refused "unsat smt-gen refused" (freeze (prop.smt-gen [[< x 0] [> x 0]] [x] 5)))))

(output "~A passed, ~A failed (prop)~%" (value prop-test.*passed*) (value prop-test.*failed*))
