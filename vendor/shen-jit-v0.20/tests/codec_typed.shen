\\ Typed code over codecs (lib/codec), which refine proves keeps within its views: tests/codec-test.shenmod loads it
\\ after tests/codec_formats.shen, asking for refine through buffer/contracts, and tests/codec_typed_checks.shen
\\ checks what it computes.

\\ How many PNG chunks follow one another from I to the view's end, found by validate, which allocates nothing,
\\ or -1 where one is not whole.
(define-checked codec-typed.chunks
  {V : buffer.view --> I : fixnum --> fixnum --> fixnum}
  {requires (fx<= 0 I) (fx<= I (buffer.length V))}
  V I N -> (if (fx= I (buffer.length V))
               N
               (let R (png-chunk.validate V I)
                 (if (fx= R -1) -1 (codec-typed.chunks V R (fx+ N 1))))))

\\ The byte after the chunk at I, which validate's promise alone puts at or past I.
(define-checked codec-typed.after
  {V : buffer.view --> I : fixnum --> fixnum}
  {requires (fx<= 0 I) (fx<= I (buffer.length V))}
  V I -> (let R (png-chunk.validate V I)
           (if (fx= R -1) -1 (if (fx< R (buffer.length V)) (buffer.u8 V R) -2))))

\\ The sum of the pings among the packets from I to End, each parsed where the last one ended, or -1. A
\\ parse's end is tested again here, as refine knows nothing of what a result holds.
(define-checked codec-typed.pings
  {V : buffer.view --> I : fixnum --> End : fixnum --> fixnum --> fixnum}
  {requires (fx<= 0 I) (fx<= I End) (fx<= End (buffer.length V))}
  V I End Sum -> (if (fx= I End)
                     Sum
                     (codec-typed.ping-sum V End Sum (packet.parse-within V I End))))

(define codec-typed.ping-sum
  {buffer.view --> fixnum --> fixnum --> (result.t (string * (packet * fixnum))) --> fixnum}
  V End Sum (:result.ok (@p P Next))
  -> (if (and (fx<= 0 Next) (fx<= Next End) (fx<= End (buffer.length V)))
         (codec-typed.pings V Next End (fx+ Sum (codec-typed.seq (packet.body P))))
         -1)
  _ _ _ _ -> -1)

(define codec-typed.seq
  {packet.body --> fixnum}
  (:ping seq <- S) -> S
  _ -> 0)

\\ Packets written one after another from I, to the end that the last one reaches.
(define codec-typed.write-all
  {(list packet) --> buffer.view --> fixnum --> (result.t (string * fixnum))}
  [] _ I -> (result.ok I)
  [P | Ps] V I -> (if (and (fx<= 0 I) (fx<= I (buffer.length V)))
                      (result.bind (packet.write! P V I) (/. Next (codec-typed.write-all Ps V Next)))
                      (result.err "outside")))

\\ A packet encoded and parsed back, as the parse's end.
(define codec-typed.round-trip
  {packet --> fixnum}
  P -> (codec-typed.parsed-end (result.bind (packet.encode P) (/. V (packet.parse V 0)))))

(define codec-typed.parsed-end
  {(result.t (string * (packet * fixnum))) --> fixnum}
  (:result.ok (@p _ End)) -> End
  _ -> -1)
