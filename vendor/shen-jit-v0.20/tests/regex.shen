\\ Unit, edge-case, error, ReDoS, and isolate tests for lib/regex (lib/regex.shenmod).
\\   build/shen-jit eval -m regex -l tests/regex.shen

(set rx-test.*passed* 0)
(set rx-test.*failed* 0)

(define rx-test.check
  Name Expected Got -> (if (= Expected Got)
                           (set rx-test.*passed* (+ 1 (value rx-test.*passed*)))
                           (do (output "FAIL ~A: expected ~S, got ~S~%" Name Expected Got)
                               (set rx-test.*failed* (+ 1 (value rx-test.*failed*))))))

(define rx-test.raises
  Name Prefix Thunk ->
    (let Msg (trap-error (do (thaw Thunk) "no-error") (/. E (error-to-string E)))
         PLen (shen-jit.bytes-length Prefix)
         Ok (and (>= (shen-jit.bytes-length Msg) PLen)
                 (= (shen-jit.bytes->string Msg 0 PLen) Prefix))
      (if Ok
          (set rx-test.*passed* (+ 1 (value rx-test.*passed*)))
          (do (output "FAIL ~A: expected error starting with ~S, got ~S~%" Name Prefix Msg)
              (set rx-test.*failed* (+ 1 (value rx-test.*failed*)))))))

\\ ---------------------------------------------------------------------------
\\ 1. Basic string compilation, match?, contains?, find, captures.

(let R (regex.compile "^[a-z_][a-z0-9_]*=([0-9]+)$")
  (do
    (rx-test.check "regex? true" true (regex.regex? R))
    (rx-test.check "regex? false" false (regex.regex? 42))
    (rx-test.check "outer ^..$ compiles to DFA" true (regex.dfa? R))
    (rx-test.check "capture count includes group 0" 2 (regex.capture-count R))
    (rx-test.check "match? true" true (regex.match-string? R "count_1=42"))
    (rx-test.check "match? false" false (regex.match-string? R "42=count"))
    (rx-test.check "contains? anchored true" true (regex.contains-string? R "a=0"))
    (rx-test.check "contains? anchored false" false (regex.contains-string? R " a=0 "))
    (rx-test.check "find-string anchored" [(@p 0 10)] (regex.find-string R "count_1=42"))
    (rx-test.check "captures-string anchored" [[[(@p 0 10)] [(@p 8 10)]]]
      (regex.captures-string R "count_1=42"))))

\\ ---------------------------------------------------------------------------
\\ 2. SRE syntax and composition.

(let Ident [seq [or lower "_"] [* [or lower digit "_"]]]
     R (regex.sre [seq bos Ident "=" [cap [+ digit]] eos])
  (do
    (rx-test.check "sre matches" true (regex.match-string? R "foo_2=123"))
    (rx-test.check "sre rejects" false (regex.match-string? R "2foo=123"))
    (rx-test.check "sre captures" [[[(@p 0 9)] [(@p 6 9)]]] (regex.captures-string R "foo_2=123"))))

(rx-test.check "sre literal string with metachars is literal" true
  (regex.match-string? (regex.sre "a+b*(c)") "a+b*(c)"))
(rx-test.check "sre literal does not repeat" false
  (regex.match-string? (regex.sre "a+b") "aaab"))
(rx-test.check "sre byte literal" true
  (regex.match-string? (regex.sre [seq 65 66 67]) "ABC"))
(rx-test.check "sre empty" [(@p 0 0)]
  (regex.find-string (regex.sre empty) "abc"))
(rx-test.check "sre fail" []
  (regex.find-string (regex.sre fail) "abc"))
(rx-test.check "sre named classes" [true true true true true true]
  [(regex.match-string? (regex.sre [+ xdigit]) "09afAF")
   (regex.match-string? (regex.sre [+ blank]) " c#9; ")
   (regex.match-string? (regex.sre [+ upper]) "XYZ")
   (regex.match-string? (regex.sre [+ punct]) "!@#")
   (regex.match-string? (regex.sre [+ ascii]) "hi!")
   (regex.match-string? (regex.sre [not [range "0" "9"]]) "a")])
(rx-test.check "sre nocase" [true true false]
  (let R (regex.sre [nocase "Hello"])
    [(regex.match-string? R "hElLo") (regex.match-string? R "HELLO") (regex.match-string? R "world")]))
(rx-test.check "sre repeat exact and range" [false true true false]
  (let R (regex.sre [repeat 2 3 "a"])
    [(regex.match-string? R "a") (regex.match-string? R "aa")
     (regex.match-string? R "aaa") (regex.match-string? R "aaaa")]))
(rx-test.check "sre >= repeat" [false true true]
  (let R (regex.sre [>= 2 "a"])
    [(regex.match-string? R "a") (regex.match-string? R "aa") (regex.match-string? R "aaaaa")]))
(rx-test.check "sre = repeat" [false true false]
  (let R (regex.sre [= 3 "x"])
    [(regex.match-string? R "xx") (regex.match-string? R "xxx") (regex.match-string? R "xxxx")]))

\\ ---------------------------------------------------------------------------
\\ 3. Leftmost-first semantics: alternation, greedy vs non-greedy, captures, epsilon loops.

(rx-test.check "a|ab prefers a on xab" [(@p 1 2)] (regex.find-string (regex.compile "a|ab") "xab"))
(rx-test.check "ab|a prefers ab on xab" [(@p 1 3)] (regex.find-string (regex.compile "ab|a") "xab"))
(rx-test.check "a|ab full match accepts ab" true (regex.match-string? (regex.compile "a|ab") "ab"))
(rx-test.check "a+? prefers shortest at leftmost start" [(@p 1 2)] (regex.find-string (regex.compile "a+?") "xaaa"))
(rx-test.check "a+ prefers longest at leftmost start" [(@p 1 4)] (regex.find-string (regex.compile "a+") "xaaa"))
(rx-test.check "a+?b prefers leftmost start over shorter later start" [(@p 1 4)]
  (regex.find-string (regex.compile "a+?b") "xaab"))
(rx-test.check ".*?b stops at first b" [(@p 0 3)]
  (regex.find-string (regex.compile ".*?b") "axbxb"))
(rx-test.check ".*b takes last b" [(@p 0 5)]
  (regex.find-string (regex.compile ".*b") "axbxb"))
(rx-test.check "a.*b|c on acc keeps leftmost c (FoundMatch bit)" [(@p 1 2)]
  (regex.find-string (regex.compile "a.*b|c") "acc"))
(rx-test.check "a.*b|c on acxb lets earlier a.*b beat c" [(@p 0 4)]
  (regex.find-string (regex.compile "a.*b|c") "acxb"))
(rx-test.check "captures (a|ab)(b|) on ab" [[[(@p 0 2)] [(@p 0 1)] [(@p 1 2)]]]
  (regex.captures-string (regex.compile "(a|ab)(b|)") "ab"))
(rx-test.check "unmatched optional capture is none" [[[(@p 0 1)] [] [(@p 0 1)]]]
  (regex.captures-string (regex.compile "(a)|(b)") "b"))
(rx-test.check "nested captures" [[[(@p 0 2)] [(@p 0 2)] [(@p 0 1)] [(@p 1 2)]]]
  (regex.captures-string (regex.compile "((a)(b))") "ab"))
(rx-test.check "repeated capture keeps last iteration" [[[(@p 0 3)] [(@p 2 3)]]]
  (regex.captures-string (regex.compile "([a-z])+") "abc"))
(rx-test.check "epsilon loop (a*)* terminates and matches" [(@p 0 3)]
  (regex.find-string (regex.compile "(a*)*") "aaab"))
(rx-test.check "epsilon loop (|a)* matches empty on b" [(@p 0 0)]
  (regex.find-string (regex.compile "(|a)*") "b"))

\\ ---------------------------------------------------------------------------
\\ 4. Anchors, flags (?i, ?s, ?m), escapes, character classes, word boundaries.

(rx-test.check "dot excludes newline by default" false
  (regex.match-string? (regex.compile "a.b") "ac#10;b"))
(rx-test.check "(?s) dot includes newline" true
  (regex.match-string? (regex.compile "(?s)a.b") "ac#10;b"))
(rx-test.check "(?i:abc)def scopes case folding" [true false]
  (let R (regex.compile "(?i:abc)def")
    [(regex.match-string? R "ABCdef") (regex.match-string? R "ABCDEF")]))
(rx-test.check "(?m)^foo$ matches middle line" [(@p 2 5)]
  (regex.find-string (regex.compile "(?m)^foo$") "xc#10;fooc#10;y"))
(rx-test.check "default ^foo$ does not match middle line" []
  (regex.find-string (regex.compile "^foo$") "xc#10;fooc#10;y"))
(rx-test.check "trailing $ only uses reverse DFA" [true [(@p 3 6)]]
  (let R (regex.compile "foo$")
    [(regex.dfa? R) (regex.find-string R "barfoo")]))
(rx-test.check "word boundary \\b matches whole word only" [(@p 5 8)]
  (regex.find-string (regex.compile "\bcat\b") "catsc#32;catc#32;scatter"))
(rx-test.check "non-word boundary \\B" [(@p 1 4)]
  (regex.find-string (regex.compile "\Bcat\B") "scatter"))
(rx-test.check "escapes \\x41 \\0 \\t \\n" true
  (regex.match-string? (regex.compile "\x41\0\t\n") "Ac#0;c#9;c#10;"))
(rx-test.check "character class literal ] and -" [true true true false]
  (let R (regex.compile "[]a-]+")
    [(regex.match-string? R "]a-]") (regex.match-string? R "-")
     (regex.match-string? R "a") (regex.match-string? R "b")]))
(rx-test.check "negated character class [^]a]" [false false true]
  (let R (regex.compile "[^]a]")
    [(regex.match-string? R "]") (regex.match-string? R "a") (regex.match-string? R "b")]))
(rx-test.check "brace quantifiers {m}, {m,}, {m,n}, {m,n}?" [[(@p 0 3)] [(@p 0 2)]]
  [(regex.find-string (regex.compile "a{2,3}") "aaaa")
   (regex.find-string (regex.compile "a{2,3}?") "aaaa")])

\\ ---------------------------------------------------------------------------
\\ 5. Views, slices, NUL bytes, UTF-8 literals and utf8-char.

(let Base (buffer.from-string "xxxfoo=123yyy")
     Sub (buffer.slice Base 3 7) \\ "foo=123"
     R (regex.compile "^([a-z]+)=([0-9]+)$")
     R2 (regex.compile "[0-9]+")
  (do
    (rx-test.check "slice match? respects slice bounds" true (regex.match? R Sub))
    (rx-test.check "slice find returns slice-relative offsets" [(@p 4 7)] (regex.find R2 Sub))
    (rx-test.check "slice find-from offset" [(@p 5 7)] (regex.find-from R2 Sub 5))
    (rx-test.check "slice captures relative to slice" [[[(@p 0 7)] [(@p 0 3)] [(@p 4 7)]]]
      (regex.captures R Sub))))

(rx-test.check "UTF-8 literal matching" [(@p 1 5)]
  (regex.find-string (regex.compile "éλ") "aéλb"))
(rx-test.check "utf8-char matches valid 1-4 byte UTF-8" [true true true true]
  (let R (regex.sre [seq bos [+ utf8-char] eos])
    [(regex.match-string? R "A") (regex.match-string? R "é")
     (regex.match-string? R "λ") (regex.match-string? R "😀")]))
(rx-test.check "utf8-char rejects invalid UTF-8 bytes" [false false false]
  (let R (regex.sre [seq bos utf8-char eos])
       B1 (buffer.new 1)
       _ (buffer.u8-> B1 0 128) \\ lone continuation byte 0x80
       B2 (buffer.new 2)
       _ (buffer.u8-> B2 0 192) \\ overlong 0xC0 0x80
       _ (buffer.u8-> B2 1 128)
       B3 (buffer.new 3)
       _ (buffer.u8-> B3 0 237) \\ surrogate U+D800: ED A0 80
       _ (buffer.u8-> B3 1 160)
       _ (buffer.u8-> B3 2 128)
    [(regex.match? R B1) (regex.match? R B2) (regex.match? R B3)]))

\\ ---------------------------------------------------------------------------
\\ 6. find-all, split, replace-all (including empty matches and limits).

(rx-test.check "find-all-string" [(@p 1 3) (@p 5 7) (@p 9 11)]
  (regex.find-all-string (regex.compile "[0-9]+") "a12bb34cc56d" 10))
(rx-test.check "find-all-string respects limit" [(@p 1 3) (@p 5 7)]
  (regex.find-all-string (regex.compile "[0-9]+") "a12bb34cc56d" 2))
(rx-test.check "find-all-string empty matches advance cleanly" [(@p 0 0) (@p 1 1) (@p 2 2)]
  (regex.find-all-string (regex.compile "a*") "bb" 10))
(rx-test.check "split-string" ["one" "two" "three"]
  (regex.split-string (regex.compile "[,;]\s*") "one, two;  three" 10))
(rx-test.check "split view" ["a" "b" "c"]
  (map (fn buffer.string) (regex.split (regex.compile ":") (buffer.from-string "a:b:c") 10)))
(rx-test.check "replace-all-string" "x=# y=#"
  (regex.replace-all-string (regex.compile "[0-9]+") "x=12 y=345" "#" 10))
(rx-test.check "replace-all view" "a--b--c"
  (buffer.string (regex.replace-all (regex.compile ":") (buffer.from-string "a:b:c")
                   (buffer.from-string "--") 10)))

\\ ---------------------------------------------------------------------------
\\ 7. DFA state cap fallback and adversarial ReDoS (linear time).

\\ [ab]*a[ab]{10} has 2^11 = 2048 DFA states > 512 cap -> falls back to linear-time PikeVM.
(let R (regex.compile "[ab]*a[ab]{10}")
  (do
    (rx-test.check "exponential DFA pattern falls back cleanly to PikeVM" false (regex.dfa? R))
    (rx-test.check "PikeVM fallback finds match" [(@p 0 12)]
      (regex.find-string R "babbbbbbbbbb"))
    (rx-test.check "PikeVM fallback rejects non-match" []
      (regex.find-string R "bbbbbbbbbbbb"))))

\\ Classic catastrophic backtracking inputs: must finish in milliseconds.
(define rx-test.repeat-char
  N Byte -> (let B (shen-jit.bytes N) (do (rx-test.fill-byte B 0 N Byte) (buffer.wrap B))))

(define rx-test.fill-byte
  _ I N _ -> ok where (>= I N)
  B I N Byte -> (do (shen-jit.u8! B I Byte) (rx-test.fill-byte B (+ I 1) N Byte)))

(let BigA (rx-test.repeat-char 50000 97)
     R1 (regex.compile "(a+)+b")
     R2 (regex.compile "(a|aa)+b")
     R3 (regex.compile "a?a?a?a?a?a?a?a?a?a?a?a?a?a?a?a?a?a?a?a?aaaaaaaaaaaaaaaaaaaa")
     T0 (get-time run)
     M1 (regex.contains? R1 BigA)
     M2 (regex.contains? R2 BigA)
     M3 (regex.match-string? R3 "aaaaaaaaaaaaaaaaaaaa")
     T1 (get-time run)
  (do
    (rx-test.check "ReDoS (a+)+b no match" false M1)
    (rx-test.check "ReDoS (a|aa)+b no match" false M2)
    (rx-test.check "ReDoS a?^20 a^20 matches" true M3)
    (rx-test.check "ReDoS runs in linear time (< 1.0 s)" true (< (- T1 T0) 1.0))))

\\ ---------------------------------------------------------------------------
\\ 8. Error handling (exact prefixes).

(rx-test.raises "unclosed (" "regex: unclosed '('" (freeze (regex.compile "(abc")))
(rx-test.raises "unclosed [" "regex: unclosed '['" (freeze (regex.compile "[abc")))
(rx-test.raises "reversed range" "regex: invalid range" (freeze (regex.compile "[z-a]")))
(rx-test.raises "trailing backslash" "regex: trailing backslash" (freeze (regex.compile "abc\")))
(rx-test.raises "backreference rejected" "regex: backreferences" (freeze (regex.compile "(a)\1")))
(rx-test.raises "nothing to repeat" "regex: nothing to repeat" (freeze (regex.compile "*abc")))
(rx-test.raises "nested quantifier" "regex: nested quantifier" (freeze (regex.compile "a**")))
(rx-test.raises "anchor quantifier" "regex: cannot repeat anchor" (freeze (regex.compile "^+")))
(rx-test.raises "hostile repeat count" "regex: invalid repeat" (freeze (regex.compile "a{5000}")))
(rx-test.raises "huge expansion capped" "regex: pattern too large" (freeze (regex.compile "(a{50}){100}")))
(rx-test.raises "invalid hex escape" "regex: invalid" (freeze (regex.compile "\xZZ")))
(rx-test.raises "non-regex arg" "regex: " (freeze (regex.match-string? 123 "a")))
(rx-test.raises "negative find-all limit" "regex: find-all limit"
  (freeze (regex.find-all-string (regex.compile "a") "a" -1)))
(rx-test.raises "find-from OOB offset" "regex: offset"
  (freeze (regex.find-from (regex.compile "a") (buffer.from-string "ab") 5)))

\\ ---------------------------------------------------------------------------
\\ 9. Compiled regex.t is immutable and safe across isolates.

(define rx-test.iso-worker
  [R Reply] -> (channel.send Reply [(regex.match-string? R "abc42")
                                    (regex.captures-string R "abc42")]))

(let R (regex.compile "^[a-z]+([0-9]+)$")
     Ch (channel.new 1)
     _ (isolate.spawn rx-test.iso-worker [R (channel.sender Ch)])
  (rx-test.check "compiled regex runs inside an isolate"
    [true [[[(@p 0 5)] [(@p 3 5)]]]]
    (channel.receive Ch)))

\\ ---------------------------------------------------------------------------
\\ 10. Classes, escapes and groups as RE2 reads them.

\\ Under (?i) a class takes both cases before [^...] inverts it.
(rx-test.check "(?i)[^a] rejects a and A, takes b" [false false true]
  (let R (regex.compile "(?i)[^a]")
    [(regex.match-string? R "a") (regex.match-string? R "A") (regex.match-string? R "b")]))
(rx-test.check "(?i)[^a-z] rejects letters of both cases" [false false true]
  (let R (regex.compile "(?i)[^a-z]")
    [(regex.match-string? R "q") (regex.match-string? R "Q") (regex.match-string? R "1")]))
(rx-test.check "SRE [nocase [not ...]] rejects both cases" [false false]
  (let R (regex.sre [nocase [not [set "a" [not [not "b"]]]]])
    [(regex.match-string? R "A") (regex.match-string? R "B")]))

\\ Negated escapes and other classes inside brackets.
(rx-test.check "[\D] in a class" [(@p 1 2)] (regex.find-string (regex.compile "[\D]") "1x"))
(rx-test.check "[\W_]+ in a class" [(@p 2 4)] (regex.find-string (regex.compile "[\W_]+") "ab_ c"))
(rx-test.check "[^\S\n] in a class" [(@p 2 3)] (regex.find-string (regex.compile "[^\S\n]") "ac#10; b"))
(rx-test.check "SRE set of a negated class" [(@p 1 2)]
  (regex.find-string (regex.sre [set [not digit] "_"]) "1_"))
(rx-test.check "[[:digit:]]+" [(@p 1 3)] (regex.find-string (regex.compile "[[:digit:]]+") "x12"))
(rx-test.check "[[:^alpha:]]" [(@p 2 3)] (regex.find-string (regex.compile "[[:^alpha:]]") "ab1"))
(rx-test.check "[[:graph:]]+" [(@p 1 3)] (regex.find-string (regex.compile "[[:graph:]]+") " a~ "))
(rx-test.check "(?i)[^[:lower:]]" [(@p 2 3)] (regex.find-string (regex.compile "(?i)[^[:lower:]]") "aB1"))
(rx-test.check "[[:x] is the bytes [ : x" [(@p 0 1)] (regex.find-string (regex.compile "[[:x]") "x"))
(rx-test.raises "unknown POSIX class" "regex: unknown class" (freeze (regex.compile "[[:foo:]]")))

\\ An escaped letter is one of the escapes, or an error; escaped punctuation is the byte.
(rx-test.check "\a is the bell byte" true (regex.match-string? (regex.compile "\a") (n->string 7)))
(rx-test.check "escaped punctuation" [(@p 1 4)] (regex.find-string (regex.compile "\.\-\_") "a.-_"))
(rx-test.raises "\Z rejected" "regex: unsupported escape" (freeze (regex.compile "a\Z")))
(rx-test.raises "\p rejected" "regex: unsupported escape" (freeze (regex.compile "\pL")))
(rx-test.raises "\q in a class rejected" "regex: unsupported escape" (freeze (regex.compile "[\q]")))

\\ A branch that cannot match keeps its groups, so later groups keep their numbers.
(let R (regex.compile "(a)[^\x00-\xff]|(b)")
  (do
    (rx-test.check "dead branch keeps its group in the count" 3 (regex.capture-count R))
    (rx-test.check "group after a dead branch keeps its number" [[[(@p 0 1)] [] [(@p 0 1)]]]
      (regex.captures-string R "b"))))

\\ PikeVM: after a candidate dies, the prefilter finds the next one.
(let R1 (regex.compile "foo\b")
     R2 (regex.compile "(f)oo\b")
     R3 (regex.compile "x[ab]*a[ab]{10}")
  (do
    (rx-test.check "assertions run in the PikeVM" [false false false]
      [(regex.dfa? R1) (regex.dfa? R2) (regex.dfa? R3)])
    (rx-test.check "PikeVM find-all past dead candidates" [(@p 2 5) (@p 11 14)]
      (regex.find-all-string R1 "fofoo foox foo" 10))
    (rx-test.check "PikeVM captures past a dead candidate" [[[(@p 5 8)] [(@p 5 6)]]]
      (regex.captures-string R2 "foox foo"))
    (rx-test.check "DFA overflow fallback past a dead candidate" [(@p 4 17)]
      (regex.find-string R3 "xbbcxbabbbbbbbbbb"))))

(output "~A passed, ~A failed (regex)~%" (value rx-test.*passed*) (value rx-test.*failed*))
