(shen.x.namespace word
  (shadow < <= > >=)
  (export bit-not of-halves > >= u> u>=)

(define bit-not
  {t --> t}
  A -> (bit-xor A (of -1)))

\\ The word whose high 32 bits are High's low 32, and whose low 32 are Low's: a 64-bit constant in two
\\ halves, which every Shen reads as fixnums.
(define of-halves
  {fixnum --> fixnum --> t}
  High Low -> (bit-or (shl (of High) 32) (bit-and (of Low) (of 4294967295))))

(define >
  {t --> t --> boolean}
  A B -> (< B A))

(define >=
  {t --> t --> boolean}
  A B -> (<= B A))

(define u>
  {t --> t --> boolean}
  A B -> (u< B A))

(define u>=
  {t --> t --> boolean}
  A B -> (u<= B A))

)
