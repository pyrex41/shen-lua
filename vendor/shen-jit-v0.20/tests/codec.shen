\\ Binary codecs (lib/codec): what each kind of field reads, refuses and writes, what a declaration may not say, and
\\ Shen/JIT's own image header, read from the executable. Loaded after tests/codec_formats.shen, typed or not, with
\\ codec-test.*binary* the executable's path:
\\   build/shen-jit eval -m codec -m io/file -l tests/codec_formats.shen -e '(set codec-test.*binary* "build/shen-jit")' -l tests/codec.shen

(set codec-test.*passed* 0)
(set codec-test.*failed* 0)

(define codec-test.check
  Name Expected Got -> (if (= Expected Got)
                           (set codec-test.*passed* (+ 1 (value codec-test.*passed*)))
                           (do (output "FAIL ~A: expected ~S, got ~S~%" Name Expected Got)
                               (set codec-test.*failed* (+ 1 (value codec-test.*failed*))))))

(define codec-test.view
  Bytes -> (let V (buffer.new (length Bytes)) (codec-test.fill V 0 Bytes)))

(define codec-test.fill
  V _ [] -> V
  V I [B | Bs] -> (do (buffer.u8-> V I B) (codec-test.fill V (+ I 1) Bs)))

(define codec-test.bytes
  V -> (codec-test.bytes-from V 0 (buffer.length V)))

(define codec-test.bytes-from
  V I N -> (if (= I N) [] [(buffer.u8 V I) | (codec-test.bytes-from V (+ I 1) N)]))

\\ A result as [ok X] or [err Reason], and a parse's as [ok Record End].
(define codec-test.got
  (:result.ok (@p X End)) -> [ok X End]
  (:result.ok X) -> [ok X]
  (:result.err E) -> [err E])

(define codec-test.encoded
  R -> (let Got (codec-test.got R) (if (= (hd Got) ok) [ok (codec-test.bytes (hd (tl Got)))] Got)))

(define codec-test.error
  F -> (trap-error (do (thaw F) "no error") (/. E (error-to-string E))))

(define codec-test.copy
  V -> (let W (buffer.new (buffer.length V)) (buffer.copy-into! W 0 V 0 (buffer.length V))))

\\ ---------------------------------------------------------------------------
\\ PNG chunks: the length is data's.

(let Chunk (codec-test.view [0 0 0 3 73 72 68 82 97 98 99 0 0 1 0 9])
     Parsed (codec-test.got (png-chunk.parse Chunk 0))
     C (hd (tl Parsed))
  (do (codec-test.check "png validate" [15 -1 -1 -1] [(png-chunk.validate Chunk 0) (png-chunk.validate Chunk 1)
                                                       (png-chunk.validate (buffer.slice Chunk 0 14) 0)
                                                       (png-chunk.validate-within Chunk 0 14)])
      (codec-test.check "png parse" [ok 15 "IHDR" "abc" 256 3]
                        [(hd Parsed) (nth 3 Parsed) (buffer.string (png-chunk.kind C)) (buffer.string (png-chunk.data C))
                         (png-chunk.crc C) (png-chunk.length C)])
      (codec-test.check "png parse at an offset" [ok 13]
                        (let P (codec-test.got (png-chunk.parse (codec-test.view [9 0 0 0 0 65 66 67 68 0 0 0 0]) 1))
                          [(hd P) (nth 3 P)]))
      (codec-test.check "png errors" [[err "png-chunk.crc: cut short at 11"]
                                      [err "png-chunk.length: 33554432 at 0 fails (max 16777216)"]
                                      [err "png-chunk.data: cut short at 8"]
                                      [err "png-chunk.length: cut short at 0"]]
                        [(codec-test.got (png-chunk.parse (buffer.slice Chunk 0 14) 0))
                         (codec-test.got (png-chunk.parse (codec-test.view [2 0 0 0 0 0 0 0 0 0 0 0]) 0))
                         (codec-test.got (png-chunk.parse (codec-test.view [0 0 0 9 0 0 0 0 1 2 3]) 0))
                         (codec-test.got (png-chunk.parse (codec-test.view [0 0 0]) 0))])
      (codec-test.check "png encodes what it parsed" [ok (codec-test.bytes (buffer.slice Chunk 0 15))]
                        (codec-test.encoded (png-chunk.encode C)))
      (codec-test.check "png encoded-size" [15 21]
                        [(png-chunk.encoded-size C)
                         (png-chunk.encoded-size (png-chunk.make (buffer.from-string "IDAT") (buffer.from-string "123456789") 0))])))

(let C (png-chunk.make (buffer.from-string "tEXt") (buffer.from-string "hi") 4294967295)
     Out (buffer.new 20)
  (do (codec-test.check "png write! at an offset" [[ok 17] [0 0 0 0 0 0 2 116 69 88 116 104 105 255 255 255 255 0 0 0]]
                        [(codec-test.got (png-chunk.write! C Out 3)) (codec-test.bytes Out)])
      (codec-test.check "png write! with no room" [[ok 20] [err "png-chunk.crc: no room at 17"]]
                        [(codec-test.got (png-chunk.write! C Out 6)) (codec-test.got (png-chunk.write! C Out 7))])
      (codec-test.check "png write! refuses what a field does not fit"
                        [[err "png-chunk.kind: 3 bytes, not 4"] [err "png-chunk.crc: -1 does not fit u32-be"]
                         [err "png-chunk.crc: 4294967296 does not fit u32-be"]]
                        [(codec-test.got (png-chunk.encode (png-chunk.make (buffer.from-string "IDA") (buffer.from-string "") 0)))
                         (codec-test.got (png-chunk.encode (png-chunk.make (buffer.from-string "IDAT") (buffer.from-string "") -1)))
                         (codec-test.got (png-chunk.encode (png-chunk.make (buffer.from-string "IDAT") (buffer.from-string "") 4294967296)))])
      (codec-test.check "png write! refuses a length beyond its bound"
                        [err "png-chunk.length: 16777217 fails (max 16777216)"]
                        (codec-test.got (png-chunk.encode (png-chunk.make (buffer.from-string "IDAT") (buffer.new 16777217) 0))))))

\\ A stream of chunks, counted by validate alone.
(define codec-test.chunks
  V I N -> N where (= I (buffer.length V))
  V I N -> (let R (png-chunk.validate V I) (if (= R -1) -1 (codec-test.chunks V R (+ N 1)))))

(codec-test.check "png stream" [3 -1 0]
                  [(codec-test.chunks (codec-test.view [0 0 0 1 65 65 65 65 9 0 0 0 0 0 0 0 0 66 66 66 66 0 0 0 0
                                                        0 0 0 2 67 67 67 67 1 2 0 0 0 0]) 0 0)
                   (codec-test.chunks (codec-test.view [0 0 0 1 65 65 65 65 9 0 0 0 0 0]) 0 0)
                   (codec-test.chunks (buffer.new 0) 0 0)])

\\ ---------------------------------------------------------------------------
\\ Packets: a switch, its tag told by its alternative.

(codec-test.check "packet alternatives"
                  [[ok [1 0 0 1 2 5 0]] [ok [2 0 3 120 121 122 0 0]] [ok [3 2 254 255 255 255 9 0]] 1 2 3]
                  [(codec-test.encoded (packet.encode (packet.make (ping.make 258) 5)))
                   (codec-test.encoded (packet.encode (packet.make (blob.make (buffer.from-string "xyz")) 0)))
                   (codec-test.encoded (packet.encode (packet.make (goodbye.make 2 -2) 9)))
                   (packet.tag (packet.make (ping.make 0) 0)) (packet.tag (packet.make (blob.make (buffer.new 0)) 0))
                   (packet.tag (packet.make (goodbye.make 1 0) 0))])

(let Parsed (codec-test.got (packet.parse (codec-test.view [3 2 254 255 255 255 9 0]) 0))
     Body (packet.body (hd (tl Parsed)))
  (codec-test.check "packet parse" [ok 8 true 2 -2 9]
                    [(hd Parsed) (nth 3 Parsed) (goodbye? Body) (goodbye.code Body) (goodbye.reason Body)
                     (packet.check (hd (tl Parsed)))]))

(codec-test.check "packet refuses"
                  [-1 [err "packet.body: no alternative for 4 at 1"] -1 [err "goodbye.code: 4 at 1 fails (min 1) (max 3)"]
                   [err "blob.payload: cut short at 3"] -1 [err "goodbye.code: 0 fails (min 1) (max 3)"]]
                  [(packet.validate (codec-test.view [4 0 0 0 0 0 0]) 0)
                   (codec-test.got (packet.parse (codec-test.view [4 0 0 0 0 0 0]) 0))
                   (packet.validate (codec-test.view [3 4 0 0 0 0 0 0]) 0)
                   (codec-test.got (packet.parse (codec-test.view [3 4 0 0 0 0 0 0]) 0))
                   (codec-test.got (packet.parse (codec-test.view [2 0 9 1 2]) 0))
                   (packet.validate (codec-test.view [2 0 1 7]) 0)
                   (codec-test.got (packet.encode (packet.make (goodbye.make 0 0) 0)))])

\\ ---------------------------------------------------------------------------
\\ IPv4: options as long as the header's own length says.

(define codec-test.zeros
  0 -> []
  N -> [0 | (codec-test.zeros (- N 1))])

(define codec-test.ipv4
  IHL Options -> (append [(+ 64 IHL) 0 0 40 0 1 64 0 64 6 0 0 10 0 0 1 10 0 0 2] Options))

(let Plain (codec-test.view (codec-test.ipv4 5 []))
     Long (codec-test.view (codec-test.ipv4 7 [1 2 3 4 5 6 7 8 99]))
     P (codec-test.got (ipv4.parse Long 0))
  (do (codec-test.check "ipv4 options" [20 28 [ok 28] [1 2 3 4 5 6 7 8] [10 0 0 2]]
                        [(ipv4.validate Plain 0) (ipv4.validate Long 0) [(hd P) (nth 3 P)]
                         (codec-test.bytes (ipv4.options (hd (tl P)))) (codec-test.bytes (ipv4.destination (hd (tl P))))])
      (codec-test.check "ipv4 round trip" [ok (codec-test.bytes (buffer.slice Long 0 28))]
                        (codec-test.encoded (ipv4.encode (hd (tl P)))))
      (codec-test.check "ipv4 refuses"
                        [-1 [err "ipv4.options: a length of -4 at 20 is negative"] -1
                         [err "ipv4.options: cut short at 20"] -1
                         [err "ipv4.version-ihl: 101 at 0 fails (where (fx= (shen-jit.shift-right version-ihl 4) 4))"]]
                        [(ipv4.validate (codec-test.view (codec-test.ipv4 4 [])) 0)
                         (codec-test.got (ipv4.parse (codec-test.view (codec-test.ipv4 4 [])) 0))
                         (ipv4.validate (codec-test.view (codec-test.ipv4 15 [])) 0)
                         (codec-test.got (ipv4.parse (codec-test.view (codec-test.ipv4 15 [])) 0))
                         (ipv4.validate (codec-test.view [101 | (tl (codec-test.ipv4 5 []))]) 0)
                         (codec-test.got (ipv4.parse (codec-test.view [101 | (tl (codec-test.ipv4 5 []))]) 0))])
      (codec-test.check "ipv4 write! tests what the header length says of the options"
                        [err "ipv4.options: 8 bytes, not 0"]
                        (codec-test.got (ipv4.encode (ipv4.make 69 0 28 1 0 64 6 0 (buffer.new 4) (buffer.new 4) (buffer.new 8)))))))

\\ ---------------------------------------------------------------------------
\\ Floats, signed fields, a counted repeat and a constant.

(let Line (polyline.make [(point.make 1.5 -2.25 -7) (point.make 0.5 3.75 2147483647)])
     Encoded (codec-test.got (polyline.encode Line))
     V (hd (tl Encoded))
     Back (codec-test.got (polyline.parse V 0))
     Points (polyline.points (hd (tl Back)))
  (do (codec-test.check "polyline encode" [ok 43 0 2 7 255 255 255 249]
                        [(hd Encoded) (buffer.length V) (buffer.u8 V 0) (buffer.u8 V 1) (buffer.u8 V 42)
                         (buffer.u8 V 18) (buffer.u8 V 19) (buffer.u8 V 20) (buffer.u8 V 21)])
      (codec-test.check "polyline parse" [ok 43 2 2 [1.5 -2.25 -7] [0.5 3.75 2147483647]]
                        [(hd Back) (nth 3 Back) (polyline.count (hd (tl Back))) (length Points)
                         [(point.x (hd Points)) (point.y (hd Points)) (point.z (hd Points))]
                         [(point.x (nth 2 Points)) (point.y (nth 2 Points)) (point.z (nth 2 Points))]])
      (codec-test.check "polyline refuses" [-1 [err "polyline.version: 8 at 42 is not 7"] -1
                                            [err "polyline.count: 1001 at 0 fails (max 1000)"]
                                            [err "point.z: 2147483648 does not fit s32-be"]]
                        [(polyline.validate (buffer.u8-> (codec-test.copy V) 42 8) 0)
                         (codec-test.got (polyline.parse (buffer.u8-> (codec-test.copy V) 42 8) 0))
                         (polyline.validate (codec-test.view [3 233 7]) 0)
                         (codec-test.got (polyline.parse (codec-test.view [3 233 7]) 0))
                         (codec-test.got (polyline.encode (polyline.make [(point.make 0.0 0.0 2147483648)])))])))

\\ ---------------------------------------------------------------------------
\\ A repeat over bytes, and a word.

(let B (bundle.make [(packet.make (ping.make 1) 2) (packet.make (blob.make (buffer.from-string "ab")) 3)]
                    (word.of -2))
     Encoded (codec-test.encoded (bundle.encode B))
     V (codec-test.view (hd (tl Encoded)))
     Back (codec-test.got (bundle.parse V 0))
  (do (codec-test.check "bundle encode" [ok [14 0 0 0 1 0 0 0 1 2 0 2 0 2 97 98 3 0 255 255 255 255 255 255 255 254]]
                        Encoded)
      (codec-test.check "bundle parse" [ok 26 14 2 "fffffffffffffffe"]
                        [(hd Back) (nth 3 Back) (bundle.size (hd (tl Back))) (length (bundle.items (hd (tl Back))))
                         (word.hex (bundle.stamp (hd (tl Back))))])
      (codec-test.check "bundle refuses an element past its bytes" [-1 -1 [err "packet.check: cut short at 16"]]
                        [(bundle.validate (buffer.u8-> (codec-test.copy V) 0 13) 0)
                         (bundle.validate (buffer.u8-> (codec-test.copy V) 0 16) 0)
                         (codec-test.got (bundle.parse (buffer.u8-> (codec-test.copy V) 0 13) 0))])))

\\ ---------------------------------------------------------------------------
\\ A length that two fields share is stored, and a write tests both.

(codec-test.check "a shared length"
                  [[ok [2 1 2 3 4]] [err "pair-of.right: 1 bytes, not 2"] [ok 5] 2]
                  [(codec-test.encoded (pair-of.encode (pair-of.make 2 (codec-test.view [1 2]) (codec-test.view [3 4]))))
                   (codec-test.got (pair-of.encode (pair-of.make 2 (codec-test.view [1 2]) (codec-test.view [3]))))
                   (let P (codec-test.got (pair-of.parse (codec-test.view [2 1 2 3 4 5]) 0)) [(hd P) (nth 3 P)])
                   (pair-of.n (pair-of.make 2 (buffer.new 2) (buffer.new 2)))])

\\ ---------------------------------------------------------------------------
\\ Shen/JIT's image, at the end of the executable that runs this: the trailer says where it starts. A static
\\ build cannot read it, as io/file calls C through the FFI, which such a build cannot load.

(define codec-test.static?
  (:result.err E) -> (= (io.error-message E) "foreign: this static build cannot load libraries")
  _ -> false)

(define codec-test.image
  Read -> (result.let-ok File Read
            (let N (buffer.length File)
                 Trailer (codec-test.got (sjhi-trailer.parse File (- N 16)))
                 Length (word.to-fixnum (sjhi-trailer.length (hd (tl Trailer))))
                 Start (- N Length)
                 Header (codec-test.got (sjhi-header.parse File Start))
                 H (hd (tl Header))
                 Symbols (/ (word.to-fixnum (sjhi-header.symbol-words H)) 4)
                 Objects (word.to-fixnum (sjhi-header.program-words H))
                 Heap (word.to-fixnum (sjhi-header.heap-words H))
                 Stride (if (or (> Objects 134217728) (> Heap 134217728)) 24 20)
                 Body (+ (* Stride Symbols) (* 8 (+ Objects Heap)))
              [(hd Trailer) (hd Header) (nth 3 Header) (sjhi-header.validate File Start) (+ Start 120)
               (word.to-fixnum (sjhi-header.word-size H)) (and (= 7 (sjhi-header.version H)) (<= (+ 160 Body) Length))
               (= (codec-test.encoded (sjhi-header.encode H)) [ok (codec-test.bytes (buffer.slice File Start 120))])
               (sjhi-header.validate File (+ Start 1))])))

(let Read (io.read-file (value codec-test.*binary*) 268435456)
  (if (codec-test.static? Read)
      (output "the executable's image header: skipped (a static build cannot load libraries)~%")
      (let Image (codec-test.image Read)
        (codec-test.check "the executable's image header" [ok ok true true 8 true true -1]
                          [(nth 1 Image) (nth 2 Image) (= (nth 3 Image) (nth 5 Image)) (= (nth 4 Image) (nth 5 Image))
                           (nth 6 Image) (nth 7 Image) (nth 8 Image) (nth 9 Image)]))))

\\ ---------------------------------------------------------------------------
\\ What a declaration may not say.

(codec-test.check "declarations refused"
                  ["defcodec: bad has two fields named a"
                   "defcodec: bad.validate is what defcodec defines, and cannot name a field"
                   "defcodec: bad.b has (fx* a a), which is not an integer field before it, a constant, fx+ or fx- of those, or fx*, a mask or a shift to the right by a constant"
                   "defcodec: bad.a has b, which is not an integer field before it, a constant, fx+ or fx- of those, or fx*, a mask or a shift to the right by a constant"
                   "defcodec: bad.a names nowhere, which is not a codec defined before it"
                   "defcodec: bad.b has ping for two values, and a switch's value is told by its codec"
                   "defcodec: bad.b repeats nothing, which can take no bytes, so it needs (max N)"
                   "defcodec: bad.b repeats nothing over bytes, and an element that takes none would not end it"
                   "defcodec: bad.b tests c, which is not this field or a scalar before it"
                   "defcodec: bad.a is not an integer, so it has no (min N) or (max N); (where Test) tests it"
                   "defcodec: bad has a field named _, and fields that are padding are not in this version"
                   "defcodec: bad.a is (const Text) or (const Kind Value), with a value that fits, not (u8 256)"
                   "defcodec: bad.a has -4, which is below 0 whatever is read"
                   "defcodec: bad.b has (fx- (shen-jit.bit-and a 3) 4), which is below 0 whatever is read"
                   "defcodec: bad.b has (fx* a 1000000000000), which may not fit a fixnum"
                   "defcodec: bad.b has (shen-jit.bit-and (fx* a 1000000000000) 255), which may not fit a fixnum"
                   "defcodec: bad.b has an alternative for 300, which a u8 cannot hold"
                   "defcodec: bad.a has 5.0, which is not an integer field before it, a constant, fx+ or fx- of those, or fx*, a mask or a shift to the right by a constant"]
                  [(codec-test.error (freeze (macroexpand [defcodec bad [a : u8] [a : u8]])))
                   (codec-test.error (freeze (macroexpand [defcodec bad [validate : u8]])))
                   (codec-test.error (freeze (macroexpand [defcodec bad [a : u8] [b : bytes [fx* a a]]])))
                   (codec-test.error (freeze (macroexpand [defcodec bad [a : bytes b] [b : u8]])))
                   (codec-test.error (freeze (macroexpand [defcodec bad [a : nowhere]])))
                   (codec-test.error (freeze (macroexpand [defcodec bad [a : u8] [b : switch a [1 ping] [2 ping]]])))
                   (do (macroexpand [defcodec nothing [b : bytes 0]])
                       (codec-test.error (freeze (macroexpand [defcodec bad [a : u8] [b : repeat a nothing]]))))
                   (codec-test.error (freeze (macroexpand [defcodec bad [a : u8] [b : repeat-bytes a nothing]])))
                   (codec-test.error (freeze (macroexpand [defcodec bad [a : u8] [b : u8 [where [fx< b c]]] [c : u8]])))
                   (codec-test.error (freeze (macroexpand [defcodec bad [a : f64-le [max 3]]])))
                   (codec-test.error (freeze (macroexpand [defcodec bad [(intern "_") : u8]])))
                   (codec-test.error (freeze (macroexpand [defcodec bad [a : const u8 256]])))
                   (codec-test.error (freeze (macroexpand [defcodec bad [a : repeat -4 ping]])))
                   (codec-test.error (freeze (macroexpand [defcodec bad [a : u8] [b : bytes [fx- [shen-jit.bit-and a 3] 4]]])))
                   (codec-test.error (freeze (macroexpand [defcodec bad [a : u32-be] [b : bytes [fx* a 1000000000000]]])))
                   (codec-test.error (freeze (macroexpand [defcodec bad [a : u32-be] [b : bytes [shen-jit.bit-and [fx* a 1000000000000] 255]]])))
                   (codec-test.error (freeze (macroexpand [defcodec bad [a : u8] [b : switch a [300 ping]]])))
                   (codec-test.error (freeze (macroexpand [defcodec bad [a : bytes (* 2.5 2)]])))])

\\ A file is expanded whole before it loads, so a codec is known to those after it as it expands. One that
\\ names it fails as it loads where its load did not end, as one expanded here and never loaded.
(codec-test.check "a codec names only codecs that loaded"
                  ["defcodec: codec-test.user names codec-test.unloaded, whose declaration did not load" "no error"]
                  [(codec-test.error (freeze (let _ (macroexpand [defcodec codec-test.unloaded [a : u8]])
                                                 (map (fn eval) (tl (tl (tl (macroexpand [defcodec codec-test.user
                                                                                           [b : codec-test.unloaded]]))))))))
                   (codec-test.error (freeze (eval (nth 4 (macroexpand [defcodec codec-test.user [b : png-chunk]])))))])

\\ A codec that refine checks names only codecs it checked, as it could prove nothing of the others: one declared
\\ here, under (tc -), is not, and with refine loaded one declared under (tc +) refuses it.
(defcodec codec-test.unchecked (a : u8))

(let _ (tc +)
     Got (codec-test.error (freeze (macroexpand [defcodec codec-test.nesting [b : codec-test.unchecked]])))
     _ (tc -)
  (codec-test.check "a checked codec names only checked ones"
                    (if (element? buffer/contracts (shen-jit.module.loaded-list))
                        "defcodec: codec-test.nesting.b names codec-test.unchecked, which refine did not check, so it cannot prove what this one calls of it"
                        "no error")
                    Got))

\\ ---------------------------------------------------------------------------
\\ In a namespace, a codec that a field's name is also names the namespace's codec, and the field stays as written.

(shen.x.namespace codec-ns (import codec defcodec)
  (defcodec item (x : u8))
  (defcodec wrap (item : u8) (xs : repeat item item)))

(let V (codec-test.view [2 7 9 4])
     W (codec-test.got (codec-ns.wrap.parse V 0))
  (codec-test.check "a namespace's codec named as a field is" [3 ok 3 2 [7 9]]
                    [(codec-ns.wrap.validate V 0) (hd W) (nth 3 W) (codec-ns.wrap.item (hd (tl W)))
                     (map (fn codec-ns.item.x) (codec-ns.wrap.xs (hd (tl W))))]))

\\ ---------------------------------------------------------------------------
\\ Doubles that are not finite, and -0.0, encode to the bytes they were parsed from.

(define codec-test.again
  V -> (codec-test.encoded (result.bind (point.parse V 0) (/. P (point.encode (fst P))))))

(let Infinities [0 0 0 0 0 0 240 127 0 0 0 0 0 0 240 255 0 0 0 1]
     Others [0 0 0 0 0 0 248 127 0 0 0 0 0 0 0 128 255 255 255 255]
  (codec-test.check "doubles that are not finite" [[ok Infinities] [ok Others]]
                    [(codec-test.again (codec-test.view Infinities)) (codec-test.again (codec-test.view Others))]))

(if (= (value codec-test.*failed*) 0)
    (output "~A passed, 0 failed~%" (value codec-test.*passed*))
    (error "~A codec checks failed" (value codec-test.*failed*)))
