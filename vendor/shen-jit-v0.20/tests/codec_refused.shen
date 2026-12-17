\\ Typed consumers of codecs (lib/codec) that do not prove what the codecs need or promise, each loaded alone after
\\ tests/codec_formats.shen, which refine then checks.
(define-checked refused
  {V : buffer.view --> I : fixnum --> fixnum}
  V I -> (png-chunk.validate V I))
\\ next
(define-checked refused
  {V : buffer.view --> fixnum}
  V -> (let R (png-chunk.validate V 0) (if (fx< R (buffer.length V)) (buffer.u8 V R) 0)))
\\ next
(define-checked refused
  {V : buffer.view --> buffer.view}
  V -> (let R (png-chunk.validate V 0) (buffer.slice V 0 R)))
\\ next
(define-checked refused
  {V : buffer.view --> I : fixnum --> End : fixnum --> fixnum}
  {requires (fx<= 0 I) (fx<= I End)}
  V I End -> (packet.validate-within V I End))
\\ next
(define-checked refused
  {V : buffer.view --> (result.t (string * (packet * fixnum)))}
  V -> (packet.parse-within V 0 (fx+ (buffer.length V) 1)))
\\ next
(define-checked refused
  {V : buffer.view --> I : fixnum --> (result.t (string * fixnum))}
  {requires (fx<= 0 I)}
  V I -> (packet.write! (packet.make (ping.make 1) 2) V I))
\\ next
(define-checked refused
  {V : buffer.view --> I : fixnum --> End : fixnum --> fixnum}
  {requires (fx<= 0 I) (fx<= I End) (fx<= End (buffer.length V))}
  V I End -> (let R (bundle.validate-within V I End) (if (fx= R -1) 0 (buffer.u8 V R))))
