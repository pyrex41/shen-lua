(shen.x.namespace buffer
  (use shen-jit)
  (shadow index length)
  (export from-string slice bytes buffer.string => string copy-into! equal?)

(define from-string
  {string --> view}
  Text -> (wrap (shen-jit.string->bytes Text)))

(define slice
  {view --> fixnum --> fixnum --> view}
  V Start Count ->
    (let Checked (check V)
         Begin (view.start Checked)
         I (range (fx- (view.end Checked) Begin) Start Count)
         At (fx+ Begin I)
      (view.make (view.owner Checked) At (fx+ At Count))))

(define bytes
  {view --> storage}
  V -> (let Checked (check V) Start (view.start Checked)
            N (fx- (view.end Checked) Start) Out (shen-jit.bytes N)
         (shen-jit.copy-bytes Out 0 (view.owner Checked) Start N)))

(define buffer.string
  {view --> string}
  V -> (let Checked (check V) Start (view.start Checked)
         (shen-jit.bytes->string (view.owner Checked) Start (fx- (view.end Checked) Start))))

(define copy-into!
  {view --> fixnum --> view --> fixnum --> fixnum --> view}
  To I From J Count ->
    (let T (check To) F (check From)
         TStart (view.start T) FStart (view.start F)
         TI (range (fx- (view.end T) TStart) I Count)
         FJ (range (fx- (view.end F) FStart) J Count)
      (do (shen-jit.copy-bytes (view.owner T) (fx+ TStart TI)
                              (view.owner F) (fx+ FStart FJ) Count)
          To)))

\\ Count bytes copied from J of From to I of To, both views checked and both ranges within them, for a
\\ builder. copy-into! does the same once it has tested, written out: through this, a call took 8% longer.
(define unchecked-copy-into!
  {view --> fixnum --> view --> fixnum --> fixnum --> view}
  To I From J Count ->
    (do (shen-jit.copy-bytes (view.owner To) (fx+ (view.start To) I) (view.owner From) (fx+ (view.start From) J) Count)
        To))

\\ Flat inner loop: do not reload view records for every byte. Its call of itself is the if's
\\ branch, a tail call, so it goes round; under and, which tests that it gives a Boolean, it would
\\ nest a call for each byte.
(define equal-range?
  {storage --> fixnum --> storage --> fixnum --> fixnum --> boolean}
  A I B J End -> (if (fx>= I End)
                     true
                     (if (= (shen-jit.u8 A I) (shen-jit.u8 B J))
                         (equal-range? A (fx+ I 1) B (fx+ J 1) End)
                         false)))

(define equal?
  {view --> view --> boolean}
  A B -> (let X (check A) Y (check B)
              I (view.start X) J (view.start Y)
              End (view.end X)
           (if (= (fx- End I) (fx- (view.end Y) J))
               (equal-range? (view.owner X) I (view.owner Y) J End)
               false)))

)
