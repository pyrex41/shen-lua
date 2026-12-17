\\ Heap-only buffer/cursor contracts, also run by static builds.
(set buffer-test.*passed* 0)
(set buffer-test.*failed* 0)

(define buffer-test.check
  Name Expected F ->
    (let Got (trap-error (thaw F) (/. E [error (error-to-string E)]))
      (if (= Expected Got)
          (set buffer-test.*passed* (+ 1 (value buffer-test.*passed*)))
          (do (output "FAIL ~A: expected ~S, got ~S~%" Name Expected Got)
              (set buffer-test.*failed* (+ 1 (value buffer-test.*failed*)))))))

(define buffer-test.raises
  Name F -> (buffer-test.check Name true
              (freeze (trap-error (do (thaw F) false) (/. E true)))))

(buffer-test.check "zero initialization" "c#0;c#0;c#0;"
  (freeze (buffer.string (buffer.new 3))))
(buffer-test.check "empty at the end" ""
  (freeze (buffer.string (buffer.slice (buffer.from-string "abc") 3 0))))
(buffer-test.raises "negative size" (freeze (buffer.new -1)))
(buffer-test.raises "float size" (freeze (buffer.new (+ 0.5 0.5))))
(buffer-test.raises "wrong storage" (freeze (buffer.wrap "abc")))
(buffer-test.check "not a view" false (freeze (buffer.view? (absvector 0))))
(buffer-test.raises "not a view operation" (freeze (buffer.length [])))

(let B (buffer.from-string "!abcdef?") V (buffer.slice B 2 3)
  (do (buffer-test.check "logical extent" [2 5 3]
        (freeze [(buffer.offset V) (buffer.end V) (buffer.length V)]))
      (buffer-test.check "range bytes" "bcd" (freeze (buffer.string V)))
      (buffer-test.check "last byte" 100 (freeze (buffer.u8 V 2)))
      (buffer-test.raises "parent bound" (freeze (buffer.slice V 1 3)))
      (buffer-test.raises "view read bound" (freeze (buffer.u8 V 3)))
      (buffer-test.raises "negative index" (freeze (buffer.u8 V -1)))
      (buffer-test.raises "integral float index" (freeze (buffer.u8 V (+ 0.5 0.5))))
      (buffer-test.raises "negative count" (freeze (buffer.slice V 0 -1)))
      (buffer-test.raises "count overflow" (freeze (buffer.slice V 1 2305843009213693951)))
      (buffer-test.raises "invalid byte" (freeze (buffer.u8-> V 1 256)))
      (buffer-test.check "failed store changes nothing" "!abcdef?" (freeze (buffer.string B)))
      (let Saved (buffer.string V) Bytes (buffer.bytes V)
        (do (buffer.u8-> V 1 88)
            (buffer-test.check "shared mutation" "!abXdef?" (freeze (buffer.string B)))
            (buffer-test.check "independent string" "bcd" (freeze Saved))
            (buffer-test.check "independent bytes" "bcd"
              (freeze (buffer.string (buffer.wrap Bytes))))))
      (shen-jit.collect)
      (buffer-test.check "owner remains reachable" "bXd" (freeze (buffer.string V)))))

(let B (buffer.from-string "!......?") V (buffer.slice B 1 6)
  (do (buffer-test.check "u16-be store returns the view" true
        (freeze (shen-jit.same? V (buffer.u16-be-> V 0 4660))))
      (buffer-test.check "u32-be store returns the view" true
        (freeze (shen-jit.same? V (buffer.u32-be-> V 2 2309737967))))
      (buffer-test.check "unaligned big-endian values" [4660 2309737967]
        (freeze [(buffer.u16-be V 0) (buffer.u32-be V 2)]))
      (buffer-test.check "big-endian bytes and view margins" [33 18 52 137 171 205 239 63]
        (freeze (map (/. I (buffer.u8 B I)) [0 1 2 3 4 5 6 7])))
      (buffer-test.raises "u16-be read crosses the view" (freeze (buffer.u16-be V 5)))
      (buffer-test.raises "u32-be read crosses the view" (freeze (buffer.u32-be V 3)))
      (buffer-test.raises "u16-be write crosses the view" (freeze (buffer.u16-be-> V 5 0)))
      (buffer-test.raises "u32-be write crosses the view" (freeze (buffer.u32-be-> V 3 0)))
      (buffer-test.raises "negative big-endian index" (freeze (buffer.u32-be V -1)))
      (buffer-test.raises "integral float big-endian index" (freeze (buffer.u16-be V (+ 0.5 0.5))))
      (buffer-test.raises "negative unsigned store" (freeze (buffer.u16-be-> V 0 -1)))
      (buffer-test.raises "integral float unsigned store" (freeze (buffer.u32-be-> V 2 (+ 0.5 0.5))))
      (buffer-test.raises "u16-be overflow" (freeze (buffer.u16-be-> V 0 65536)))
      (buffer-test.raises "u32-be overflow" (freeze (buffer.u32-be-> V 2 4294967296)))
      (buffer-test.check "an unsigned store's error names its width, whatever its order"
        [[error "buffer: 4294967296 does not fit in an unsigned 32-bit field"]
         [error "buffer: -1 does not fit in an unsigned 32-bit field"]
         [error "buffer: 65536 does not fit in an unsigned 16-bit field"]]
        (freeze (map (/. F (trap-error (thaw F) (/. E [error (error-to-string E)])))
                     [(freeze (buffer.u32-be-> V 2 4294967296)) (freeze (buffer.u32-le-> V 2 -1))
                      (freeze (buffer.u16-le-> V 0 65536))])))
      (buffer-test.check "failed big-endian stores preserve the bytes" [33 18 52 137 171 205 239 63]
        (freeze (map (/. I (buffer.u8 B I)) [0 1 2 3 4 5 6 7])))
      (buffer.u16-be-> V 0 65535)
      (buffer.u32-be-> V 2 4294967295)
      (buffer-test.check "max unsigned values" [65535 4294967295]
        (freeze [(buffer.u16-be V 0) (buffer.u32-be V 2)]))))

(let B (buffer.from-string "abcdef")
  (do (buffer.copy-into! B 1 B 0 5)
      (buffer-test.check "overlap to the right" "aabcde" (freeze (buffer.string B)))
      (buffer.copy-into! B 0 B 1 5)
      (buffer-test.check "overlap to the left" "abcdee" (freeze (buffer.string B)))
      (buffer-test.raises "copy destination range" (freeze (buffer.copy-into! B 2 B 0 5)))
      (buffer-test.raises "copy source range" (freeze (buffer.copy-into! B 0 B 2 5)))
      (buffer-test.check "failed copies change nothing" "abcdee" (freeze (buffer.string B)))
      (buffer-test.check "empty copy" true (freeze (shen-jit.same? B (buffer.copy-into! B 6 B 6 0))))))

(buffer-test.check "logical equality ignores owner margins" true
  (freeze (buffer.equal? (buffer.slice (buffer.from-string "!abc?") 1 3)
                         (buffer.from-string "abc"))))
(buffer-test.check "logical inequality" false
  (freeze (buffer.equal? (buffer.from-string "abc") (buffer.from-string "abd"))))
(buffer-test.check "different lengths" false
  (freeze (buffer.equal? (buffer.from-string "abc") (buffer.from-string "ab"))))
(buffer-test.check "empty equality" true
  (freeze (buffer.equal? (buffer.new 0) (buffer.slice (buffer.from-string "x") 1 0))))
\\ Long views, unequal only at their last byte.
(let A (buffer.new 4194304)
     B (buffer.new 4194304)
  (do (buffer-test.check "long equality" true (freeze (buffer.equal? A B)))
      (buffer.u8-> B 4194303 1)
      (buffer-test.check "long inequality at the last byte" false (freeze (buffer.equal? A B)))))

(let C (cursor.new (buffer.slice (buffer.from-string "!tag=42?") 1 6))
  (do (buffer-test.check "cursor initial position" [0 1 6]
        (freeze [(cursor.position C) (cursor.offset C) (cursor.remaining C)]))
      (buffer-test.check "peek does not move" [116 0]
        (freeze [(cursor.peek C) (cursor.position C)]))
      (buffer-test.check "text and byte reads" ["tag" 61 "42" -1 -1 6]
        (freeze [(cursor.string C 3) (cursor.read C) (cursor.string C 2)
                 (cursor.read C) (cursor.read C) (cursor.position C)]))
      (cursor.seek C 1)
      (buffer-test.raises "failed capture" (freeze (cursor.string C 6)))
      (buffer-test.raises "failed skip" (freeze (cursor.skip C 6)))
      (buffer-test.raises "failed seek" (freeze (cursor.seek C 7)))
      (buffer-test.raises "float skip" (freeze (cursor.skip C (+ 0.5 0.5))))
      (buffer-test.check "failed movement leaves position" 1 (freeze (cursor.position C)))
      (let Fork (cursor.fork C)
        (do (cursor.skip Fork 2)
            (buffer-test.check "forked positions" [1 3]
              (freeze [(cursor.position C) (cursor.position Fork)]))))
      (let Borrowed (cursor.view C 2)
        (do (buffer.u8-> Borrowed 0 88)
            (buffer-test.check "borrowed cursor capture" "tXg=42"
              (freeze (buffer.string (cursor.buffer C))))))
      (cursor.seek C 0)
      (let Owned (cursor.bytes C 3)
        (do (buffer.u8-> (cursor.buffer C) 0 90)
            (buffer-test.check "owned cursor capture" "tXg"
              (freeze (buffer.string (buffer.wrap Owned))))))
      (cursor.seek C 6)
      (buffer-test.check "empty capture at boundary" ["" 6]
        (freeze [(cursor.string C 0) (cursor.position C)]))))

\\ Every subrange of a small poisoned owner, with an independent string oracle.
(define buffer-test.subranges
  Owner Start Count ->
    (if (> Count (- 6 Start))
        (if (= Start 6) true (buffer-test.subranges Owner (+ Start 1) 0))
        (do (buffer-test.check "subrange oracle"
              (shen-jit.bytes->string Owner (+ Start 1) Count)
              (freeze (buffer.string (buffer.slice (buffer.slice (buffer.wrap Owner) 1 6) Start Count))))
            (buffer-test.subranges Owner Start (+ Count 1)))))
(buffer-test.subranges (shen-jit.string->bytes "!abcdef?") 0 0)

\\ buffer.shen's operations call the typed checks of a file read before them, so each call knows
\\ the arity of what it calls and tests nothing for it.
(define buffer-test.tests-arity?
  [shen-jit.arity? | _] -> true
  [X | Y] -> (or (buffer-test.tests-arity? X) (buffer-test.tests-arity? Y))
  _ -> false)
(buffer-test.check "calls of the checks know their arities" [false false false false]
  (freeze (map (/. F (buffer-test.tests-arity? (shen-jit.code F)))
               [buffer.slice buffer.copy-into! buffer.append! buffer.append-byte!])))

\\ append-string! appends a string's bytes in place, by byte offsets, and refuses what append! would.
(buffer-test.check "a string's bytes appended" "<héllo>"
  (freeze (let B (buffer.builder 16)
               _ (buffer.append-byte! B 60)
               _ (buffer.append-string! B "héllo, world" 0 6)
               _ (buffer.append-string! B "" 0 0)
               _ (buffer.append-byte! B 62)
            (buffer.string (buffer.finish B)))))
(buffer-test.check "a string's bytes in the middle" "llo"
  (freeze (let B (buffer.builder 8) _ (buffer.append-string! B "hello" 2 5) (buffer.string (buffer.finish B)))))
(buffer-test.raises "a range past the string's end" (freeze (buffer.append-string! (buffer.builder 8) "abc" 2 5)))
(buffer-test.raises "a range that runs backwards" (freeze (buffer.append-string! (buffer.builder 8) "abc" 2 1)))
(buffer-test.raises "a negative start" (freeze (buffer.append-string! (buffer.builder 8) "abc" -1 1)))
(buffer-test.raises "past the builder's limit" (freeze (buffer.append-string! (buffer.builder 2) "abc" 0 3)))
(buffer-test.check "the limit leaves what was appended" "ab"
  (freeze (let B (buffer.builder 3)
               _ (buffer.append-string! B "ab" 0 2)
               _ (trap-error (buffer.append-string! B "cd" 0 2) (/. E skip))
            (buffer.string (buffer.finish B)))))
(buffer-test.raises "after finish" (freeze (let B (buffer.builder 8) _ (buffer.finish B) (buffer.append-string! B "a" 0 1))))

(output "~A passed, ~A failed~%" (value buffer-test.*passed*) (value buffer-test.*failed*))
