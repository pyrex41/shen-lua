\\ A typed loop over a view, which tests/buffer_registers.shen loads under (tc +).
(define buffer-loop.sum {buffer.view --> fixnum --> fixnum --> fixnum --> fixnum}
  V I N Acc -> (if (fx>= I N) Acc (buffer-loop.sum V (fx+ I 1) N (fx+ Acc (buffer.u8 V I)))))

\\ A loop that writes into W before it reads V each round: W's check goes before the loop, as nothing
\\ comes before it, and V's stays in the loop, after the write.
(define buffer-loop.marked {buffer.view --> buffer.view --> fixnum --> fixnum --> fixnum --> fixnum}
  W V I N Acc -> (if (fx>= I N)
                     Acc
                     (let Marked (buffer.u8-> W I 1)
                       (buffer-loop.marked W V (fx+ I 1) N (fx+ Acc (buffer.u8 V I))))))

\\ A loop that writes into the view it passes on, each round: the check goes before the loop.
(define buffer-loop.fill {buffer.view --> fixnum --> fixnum --> fixnum --> fixnum}
  V I N Byte -> (if (fx>= I N) I (do (buffer.u8-> V I Byte) (buffer-loop.fill V (fx+ I 1) N Byte))))

\\ Loops whose index goes down, or up by what they read: each round that reads past either end
\\ raises as it did, as the loop runs unchecked only where the index is within the view.
(define buffer-loop.down {buffer.view --> fixnum --> fixnum --> fixnum --> fixnum}
  V I N Acc -> (if (fx>= I N) Acc (buffer-loop.down V (fx- I 1) N (fx+ Acc (buffer.u8 V I)))))
(define buffer-loop.hop {buffer.view --> fixnum --> fixnum --> fixnum --> fixnum}
  V I N Acc -> (if (fx>= I N) Acc (buffer-loop.hop V (fx+ I (buffer.u8 V I)) N (fx+ Acc 1))))

\\ Loops whose index goes down to what their head tests: the step comes before the read, and where
\\ the test finds the index at or above a constant, or above a fixnum, it cannot overflow there, so
\\ the check goes before the loop. At or above a fixnum that may be the least, it may, so the step
\\ also runs once before the check, before the loop, and stays checked in it.
(define buffer-loop.back {buffer.view --> fixnum --> fixnum --> fixnum}
  V I Acc -> (if (fx< I 0) Acc (buffer-loop.back V (fx- I 1) (fx+ Acc (buffer.u8 V I)))))
(define buffer-loop.back-to {buffer.view --> fixnum --> fixnum --> fixnum --> fixnum}
  V Low I Acc -> (if (fx<= I Low) Acc (buffer-loop.back-to V Low (fx- I 1) (fx+ Acc (buffer.u8 V (fx- I 1))))))
(define buffer-loop.back-from {buffer.view --> fixnum --> fixnum --> fixnum --> fixnum}
  V Low I Acc -> (if (fx< I Low) Acc (buffer-loop.back-from V Low (fx- I 1) (fx+ Acc (buffer.u8 V I)))))

\\ A loop that counts down to 0 by =, as a pattern of 0 does: its step comes before the read and may
\\ leave the fixnums, so it runs once before the check, which goes before the loop.
(define buffer-loop.count-down {buffer.view --> fixnum --> fixnum --> fixnum}
  _ 0 Acc -> Acc
  V I Acc -> (buffer-loop.count-down V (fx- I 1) (fx+ Acc (buffer.u8 V (fx- I 1)))))

\\ A loop that counts down past 1 reading at I - 1 and at I: a round where I - 1 is below the view's
\\ length runs without the first read's test, which the head's passes, and keeps the second's.
(define buffer-loop.down-pairs {buffer.view --> fixnum --> fixnum --> fixnum}
  V I Acc -> (if (fx<= I 0) Acc (buffer-loop.down-pairs V (fx- I 1) (fx+ Acc (fx+ (buffer.u8 V (fx- I 1)) (buffer.u8 V I))))))

\\ Two reads of one view a round: both checks go before the loop.
(define buffer-loop.pairs {buffer.view --> fixnum --> fixnum --> fixnum --> fixnum}
  V I N Acc -> (if (fx>= I N) Acc (buffer-loop.pairs V (fx+ I 1) N (fx+ Acc (fx+ (buffer.u8 V I) (buffer.u8 V 0))))))

\\ A loop inlined here whose view starts as the outer one's and changes each round: what it reads is its own.
(define buffer-loop.end-of {buffer.view --> buffer.view --> fixnum --> fixnum}
  U W K -> (if (fx>= K 1) (buffer.view.end U) (buffer-loop.end-of W U (fx+ K 1))))
(define buffer-loop.with-ends {buffer.view --> buffer.view --> fixnum --> fixnum --> fixnum --> fixnum}
  V O I N Acc -> (if (fx>= I N)
                     Acc
                     (buffer-loop.with-ends V O (fx+ I 1) N (fx+ Acc (fx+ (buffer.u8 V I) (buffer-loop.end-of V O 0))))))

\\ A door with a check that a call can change: declared a check in tests/buffer_registers.shen.
(defstruct buffer-loop.door (mutable open : boolean))
(define buffer-loop.open-door {buffer-loop.door --> buffer-loop.door}
  D -> (if (buffer-loop.door.open D) D (simple-error "door: closed")))
(define buffer-loop.shut {buffer-loop.door --> buffer-loop.door}
  D -> (trap-error (buffer-loop.door.open-> D false) (/. E D)))

\\ A loop that sets a struct's field each round writes into an object: its check stays in the loop.
(define buffer-loop.mark-zeros {buffer.view --> fixnum --> fixnum --> buffer-loop.door --> fixnum}
  V I N D -> (if (fx>= I N)
                 I
                 (do (buffer-loop.door.open-> D (fx= (buffer.u8 V I) 0)) (buffer-loop.mark-zeros V (fx+ I 1) N D))))

\\ Loops over 16- and 32-bit fields, stepping by their width: their checks go before the loop too.
(define buffer-loop.sum16 {buffer.view --> fixnum --> fixnum --> fixnum --> fixnum}
  V I N Acc -> (if (fx>= I N) Acc (buffer-loop.sum16 V (fx+ I 2) N (fx+ Acc (buffer.u16-be V I)))))
(define buffer-loop.sum32 {buffer.view --> fixnum --> fixnum --> fixnum --> fixnum}
  V I N Acc -> (if (fx>= I N) Acc (buffer-loop.sum32 V (fx+ I 4) N (fx+ Acc (buffer.u32-be V I)))))

\\ A test as field-offset's, of a field as wide as the greatest fixnum and one: a view is never that long.
(define buffer-loop.widest {buffer.view --> fixnum --> fixnum}
  V I -> (let Length (buffer.length V)
           (if (and (fx<= 2305843009213693951 Length) (buffer.below? I (fx- Length 2305843009213693951)))
               I
               (error "buffer-loop: no such field"))))
(define buffer-loop.sum-widest {buffer.view --> fixnum --> fixnum --> fixnum --> fixnum}
  V I N Acc -> (if (fx>= I N) Acc (buffer-loop.sum-widest V (fx+ I 1) N (fx+ Acc (buffer-loop.widest V I)))))

\\ A loop whose branch tests the view's type again, after reading it: its check goes, but its fields are
\\ read in the loop.
(define buffer-loop.typed-again {buffer.view --> fixnum --> fixnum --> fixnum --> fixnum}
  V I N Acc -> (if (fx>= I N)
                   Acc
                   (buffer-loop.typed-again V (fx+ I 1) N (fx+ Acc (fx+ (buffer.u8 V I) (if (buffer.view? V) 1 0))))))

\\ A tag whose name a call changes, declared a check in tests/buffer_registers.shen: the loop reads the
\\ name, and a way out renames it by a call and reads it again.
(defstruct buffer-loop.tag (mutable name : string))
(define buffer-loop.named {buffer-loop.tag --> buffer-loop.tag}
  T -> (if (buffer-loop.tag? T) T (simple-error "not a tag")))
(define buffer-loop.rename {buffer-loop.tag --> buffer-loop.tag}
  T -> (trap-error (buffer-loop.tag.name-> T "new") (/. E T)))

\\ A span of two fixnums, guarded in tests/buffer_registers.shen: tests hoisting of loop-invariant
\\ arithmetic out of guarded loops, including non-speculative overflow behaviour.
(defstruct buffer-loop.span (lo : fixnum) (hi : fixnum))
(define buffer-loop.valid-span {buffer-loop.span --> buffer-loop.span}
  S -> (if (buffer-loop.span? S) S (simple-error "not a span")))
