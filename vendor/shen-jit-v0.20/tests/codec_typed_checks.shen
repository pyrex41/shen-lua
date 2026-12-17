\\ What the typed consumers of tests/codec_typed.shen compute, over bytes made here, and that a codec in a module
\\ that does not ask for buffer's contracts (tests/codec_plain.shen) is defined as without refine.

(set codec-typed.*passed* 0)
(set codec-typed.*failed* 0)

(define codec-typed.check
  Name Expected Got -> (if (= Expected Got)
                           (set codec-typed.*passed* (+ 1 (value codec-typed.*passed*)))
                           (do (output "FAIL ~A: expected ~S, got ~S~%" Name Expected Got)
                               (set codec-typed.*failed* (+ 1 (value codec-typed.*failed*))))))

(define codec-typed.view
  Bytes -> (codec-typed.fill (buffer.new (length Bytes)) 0 Bytes))

(define codec-typed.fill
  V _ [] -> V
  V I [B | Bs] -> (do (buffer.u8-> V I B) (codec-typed.fill V (+ I 1) Bs)))

(define codec-typed.error
  F -> (trap-error (do (thaw F) "no error") (/. E (error-to-string E))))

\\ Two chunks of IDAT, each of one byte, then a byte that is no chunk.
(let Chunk [0 0 0 1 73 68 65 84 120 0 0 0 0]
     Stream (codec-typed.view (append Chunk Chunk [33]))
  (do (codec-typed.check "chunks counted by validate" 2 (codec-typed.chunks (buffer.slice Stream 0 26) 0 0))
      (codec-typed.check "a byte that is no chunk" -1 (codec-typed.chunks Stream 0 0))
      (codec-typed.check "the byte after a chunk" [0 33 -2] [(codec-typed.after Stream 0) (codec-typed.after Stream 13)
                                                             (codec-typed.after (buffer.slice Stream 0 26) 13)])))

\\ Four packets written into a view made for them, and their pings summed as they are parsed back.
(let Packets [(packet.make (ping.make 40) 1) (packet.make (blob.make (buffer.from-string "skip")) 2)
              (packet.make (ping.make 2) 3) (packet.make (goodbye.make 3 -1) 4)]
     Size (sum (map (/. P (packet.encoded-size P)) Packets))
     Out (buffer.new Size)
     Written (codec-typed.write-all Packets Out 0)
  (do (codec-typed.check "packets written one after another" [31 true] [Size (= Written (result.ok 31))])
      (codec-typed.check "pings summed as packets are parsed" 42 (codec-typed.pings Out 0 Size 0))
      (codec-typed.check "a packet cut short ends the sum" -1 (codec-typed.pings (buffer.slice Out 0 30) 0 30 0))
      (codec-typed.check "packets written into too little room" (result.err "packet.check: no room at 29")
                         (codec-typed.write-all Packets (buffer.new 30) 0))
      (codec-typed.check "packets encoded and parsed back" [7 9 7 8] (map (/. P (codec-typed.round-trip P)) Packets))))

\\ Under refine a checked definition refuses a call that breaks what it needs; one defined without refine reads
\\ outside the view, which the view refuses.
(let V (buffer.new 2)
  (codec-typed.check "what refine checks, and what is defined without it"
                     ["png-chunk.validate: not so: (fx<= 0 Offset)" "codec-plain.pair.validate: -1 to 2 is outside a view of 2 bytes"]
                     [(codec-typed.error (freeze (png-chunk.validate V -1)))
                      (codec-typed.error (freeze (codec-plain.pair.validate V -1)))]))

(if (= (value codec-typed.*failed*) 0)
    (output "~A passed, 0 failed~%" (value codec-typed.*passed*))
    (error "~A typed codec checks failed" (value codec-typed.*failed*)))
