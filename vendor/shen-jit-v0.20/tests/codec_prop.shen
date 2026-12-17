\\ Properties of codecs (lib/codec), over generated records and bytes: a record encoded parses back to a record that
\\ encodes to the same bytes; validate agrees with parse, and neither raises, on records cut short, changed or
\\ after junk, and on random bytes; write! agrees with encode wherever it has room. Loaded after
\\ tests/codec_formats.shen:
\\   build/shen-jit eval -m prop -m codec -l tests/codec_formats.shen -l tests/codec_prop.shen

(set codec-prop.*passed* 0)
(set codec-prop.*failed* 0)

(define codec-prop.check
  Name Res -> (if (prop.passed? Res)
                  (set codec-prop.*passed* (+ 1 (value codec-prop.*passed*)))
                  (do (output "FAIL ~A~%~A~%" Name (prop.format Res))
                      (set codec-prop.*failed* (+ 1 (value codec-prop.*failed*))))))

\\ ---------------------------------------------------------------------------
\\ Records.

(define codec-prop.u8 -> (prop.fixnum-range 0 255))
(define codec-prop.u16 -> (prop.fixnum-range 0 65535))
(define codec-prop.u32 -> (prop.fixnum-range 0 4294967295))
(define codec-prop.s32 -> (prop.fixnum-range -2147483648 2147483647))

(define codec-prop.view
  N -> (prop.map (fn buffer.wrap) (prop.bytes N)))

(define codec-prop.exactly
  N -> (prop.map (/. B (codec-prop.fill (buffer.new N) 0 B)) (prop.list-of-length N (codec-prop.u8))))

(define codec-prop.fill
  V _ [] -> V
  V I [B | Bs] -> (do (buffer.u8-> V I B) (codec-prop.fill V (+ I 1) Bs)))

(define codec-prop.word
  -> (prop.map (/. P (word.of-halves (fst P) (snd P)))
               (prop.pair (codec-prop.u32) (codec-prop.u32))))

(define codec-prop.made
  F Gens -> (prop.map (/. Args (codec-prop.apply F Args)) (prop.tuple Gens)))

(define codec-prop.apply
  F [] -> F
  F [X | Xs] -> (codec-prop.apply (F X) Xs))

(define codec-prop.png-chunk
  -> (codec-prop.made (fn png-chunk.make) [(codec-prop.exactly 4) (codec-prop.view 40) (codec-prop.u32)]))

(define codec-prop.packet
  -> (codec-prop.made (fn packet.make)
       [(prop.one-of [(prop.map (fn ping.make) (codec-prop.u32))
                      (prop.map (fn blob.make) (codec-prop.view 24))
                      (codec-prop.made (fn goodbye.make) [(prop.fixnum-range 1 3) (codec-prop.s32)])])
        (codec-prop.u16)]))

\\ Version 4 and a header of 5 to 15 words, whose options take what is beyond 5.
(define codec-prop.ipv4
  -> (prop.bind (prop.fixnum-range 5 15)
       (/. Words (codec-prop.made (fn ipv4.make)
                   [(prop.constant (+ 64 Words)) (codec-prop.u8) (prop.fixnum-range 20 65535) (codec-prop.u16)
                    (codec-prop.u16) (codec-prop.u8) (codec-prop.u8) (codec-prop.u16) (codec-prop.exactly 4)
                    (codec-prop.exactly 4) (codec-prop.exactly (* 4 (- Words 5)))]))))

(define codec-prop.sjhi-header
  -> (codec-prop.made (fn sjhi-header.make)
       [(codec-prop.u32) (codec-prop.exactly 32) (codec-prop.word) (codec-prop.word) (codec-prop.word)
        (codec-prop.word) (codec-prop.word) (codec-prop.word) (codec-prop.word) (codec-prop.word)
        (codec-prop.word) (codec-prop.word)]))

(define codec-prop.point
  -> (codec-prop.made (fn point.make) [(prop.finite-float) (prop.finite-float) (codec-prop.s32)]))

(define codec-prop.polyline
  -> (prop.map (fn polyline.make) (prop.list 12 (codec-prop.point))))

(define codec-prop.bundle
  -> (codec-prop.made (fn bundle.make) [(prop.list 8 (codec-prop.packet)) (codec-prop.word)]))

(define codec-prop.pair-of
  -> (prop.bind (prop.fixnum-range 0 12)
       (/. N (codec-prop.made (fn pair-of.make) [(prop.constant N) (codec-prop.exactly N) (codec-prop.exactly N)]))))

\\ Each codec: its name, its records, and what it defines.
(define codec-prop.codecs
  -> [[png-chunk (codec-prop.png-chunk)] [packet (codec-prop.packet)] [ipv4 (codec-prop.ipv4)]
      [sjhi-header (codec-prop.sjhi-header)] [polyline (codec-prop.polyline)] [bundle (codec-prop.bundle)]
      [pair-of (codec-prop.pair-of)]])

(define codec-prop.of
  C S -> (function (intern (@s (str C) "." S))))

\\ ---------------------------------------------------------------------------
\\ Properties.

(define codec-prop.encoded
  C X -> (let E ((codec-prop.of C "encode") X)
           (if (result.ok? E) (codec-prop.value E) (error "~A.encode: ~A" C (codec-prop.value E)))))

(define codec-prop.value
  (:result.ok X) -> X
  (:result.err E) -> E)

\\ Parsed back from where it was encoded, it ends there, and encodes to the same bytes, as many as it says.
(define codec-prop.round-trip
  C X -> (let V (codec-prop.encoded C X)
              Parsed ((codec-prop.of C "parse") V 0)
           (and (= (buffer.length V) ((codec-prop.of C "encoded-size") X))
                (result.ok? Parsed)
                (= (snd (codec-prop.value Parsed)) (buffer.length V))
                (buffer.equal? (codec-prop.encoded C (fst (codec-prop.value Parsed))) V))))

\\ An encoded record after Junk bytes, with one byte set where At is not -1, and cut to Cut bytes beyond the junk:
\\ the view, the junk's length and the end.
(define codec-prop.mangled
  C Gen -> (prop.bind Gen
             (/. X (let Bytes (codec-prop.encoded C X)
                        N (buffer.length Bytes)
                     (prop.map (/. Choices (codec-prop.mangle Bytes Choices))
                               (prop.tuple [(prop.fixnum-range 0 3)
                                            (prop.one-of [(prop.constant N) (prop.fixnum-range 0 (+ N 2))])
                                            (prop.one-of [(prop.constant -1) (prop.fixnum-range 0 (- N 1))])
                                            (codec-prop.u8) (prop.fixnum-range 0 3)]))))))

(define codec-prop.mangle
  Bytes [Junk Cut At B Tail]
  -> (let N (buffer.length Bytes)
          Total (+ Junk N Tail)
          V (buffer.new Total)
          _ (buffer.copy-into! V Junk Bytes 0 N)
          _ (if (>= At 0) (buffer.u8-> V (+ Junk At) B) V)
       [V Junk (codec-prop.min Total (+ Junk Cut))]))

(define codec-prop.min
  A B -> (if (< A B) A B))

(define codec-prop.agrees?
  C V I End -> (trap-error (codec-prop.same-end? ((codec-prop.of C "validate-within") V I End)
                                                 ((codec-prop.of C "parse-within") V I End))
                           (/. E (do (output "~A raises: ~A~%" C (error-to-string E)) false))))

(define codec-prop.same-end?
  -1 (:result.err _) -> true
  R (:result.ok (@p _ End)) -> (= R End)
  _ _ -> false)

\\ From the junk's end and from its start, up to the cut, and up to the view's end.
(define codec-prop.agree-mangled?
  C [V Junk End] -> (and (codec-prop.agrees? C V Junk End) (codec-prop.agrees? C V 0 End)
                         (codec-prop.agrees? C V Junk (buffer.length V))))

\\ Random bytes from every offset.
(define codec-prop.agree-random?
  C V -> (codec-prop.agree-from? C V 0 (buffer.length V)))

(define codec-prop.agree-from?
  C V I N -> (or (> I N) (and (codec-prop.agrees? C V I N) (codec-prop.agree-from? C V (+ I 1) N))))

\\ Written at I of a view of Length bytes, it fits where it has room, and writes what encode makes.
(define codec-prop.writes?
  C [X Length At]
  -> (let Bytes (codec-prop.encoded C X)
          N (buffer.length Bytes)
          I (codec-prop.min At Length)
          V (buffer.new Length)
          Written (trap-error ((codec-prop.of C "write!") X V I) (/. E (result.err (error-to-string E))))
       (if (<= (+ I N) Length)
           (and (= Written (result.ok (+ I N))) (buffer.equal? (buffer.slice V I N) Bytes))
           (result.err? Written))))

(define codec-prop.trials
  -> 300)

(map (/. Codec (let C (hd Codec)
                    Gen (hd (tl Codec))
                 (do (codec-prop.check (make-string "~A: round trip" C)
                       (prop.check (make-string "~A round trip" C) (codec-prop.trials) Gen (codec-prop.round-trip C)))
                     (codec-prop.check (make-string "~A: validate and parse agree on mangled bytes" C)
                       (prop.check (make-string "~A mangled" C) (codec-prop.trials) (codec-prop.mangled C Gen)
                                   (codec-prop.agree-mangled? C)))
                     (codec-prop.check (make-string "~A: validate and parse agree on random bytes" C)
                       (prop.check (make-string "~A random" C) (codec-prop.trials) (codec-prop.view 48)
                                   (codec-prop.agree-random? C)))
                     (codec-prop.check (make-string "~A: write! agrees with encode" C)
                       (prop.check (make-string "~A write!" C) (codec-prop.trials)
                                   (prop.tuple [Gen (prop.fixnum-range 0 160) (prop.fixnum-range 0 160)])
                                   (codec-prop.writes? C))))))
     (codec-prop.codecs))

(if (= (value codec-prop.*failed*) 0)
    (output "~A passed, 0 failed~%" (value codec-prop.*passed*))
    (error "~A codec properties failed" (value codec-prop.*failed*)))
