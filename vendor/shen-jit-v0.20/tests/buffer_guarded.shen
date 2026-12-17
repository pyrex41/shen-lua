\\ Typed loops over a check that tests/buffer_registers.shen declares before loading them.
\\ The way out at I = 2 shuts the door by a call and checks it again: that check stays.
(define buffer-guarded.walk {buffer-loop.door --> buffer.storage --> fixnum --> fixnum --> fixnum --> fixnum}
  D B I N Acc -> (if (fx>= I N)
                     Acc
                     (let E (buffer-loop.open-door D)
                       (if (fx= I 2)
                           (do (buffer-loop.shut E) (buffer-loop.open-door E) 100)
                           (buffer-guarded.walk D B (fx+ I 1) N (fx+ Acc (shen-jit.u8 B I)))))))

(define buffer-guarded.names {buffer-loop.tag --> buffer.storage --> fixnum --> fixnum --> fixnum --> fixnum}
  T B I N Acc -> (if (fx>= I N)
                     Acc
                     (let D (buffer-loop.named T)
                       (if (fx= I 2)
                           (do (buffer-loop.rename D) (if (= (buffer-loop.tag.name D) "new") 100 0))
                           (buffer-guarded.names T B (fx+ I 1) N
                                                 (fx+ Acc (fx+ (shen-jit.u8 B I) (if (= (buffer-loop.tag.name D) "old") 0 1))))))))

\\ Unconditional invariant difference of hoisted fixnum fields: hoisted before the loop, still guarded
\\ by the loop test so 0 iterations never overflows.
(define buffer-guarded.span-sum {buffer-loop.span --> fixnum --> fixnum --> fixnum --> fixnum}
  S I N Acc -> (if (fx>= I N)
                   Acc
                   (let C (buffer-loop.valid-span S)
                        D (fx- (buffer-loop.span.hi C) (buffer-loop.span.lo C))
                     (buffer-guarded.span-sum S (fx+ I 1) N (fx+ Acc D)))))

\\ Conditional invariant difference inside an if branch: must stay inside the loop.
(define buffer-guarded.span-branch {buffer-loop.span --> fixnum --> fixnum --> fixnum --> fixnum}
  S I N Acc -> (if (fx>= I N)
                   Acc
                   (let C (buffer-loop.valid-span S)
                     (buffer-guarded.span-branch S (fx+ I 1) N
                       (if (fx= I 0)
                           Acc
                           (fx+ Acc (fx- (buffer-loop.span.hi C) (buffer-loop.span.lo C))))))))

\\ Invariant difference after a byte store: must stay inside the loop so the store runs before overflow.
(define buffer-guarded.span-after-write {buffer-loop.span --> buffer.storage --> fixnum --> fixnum --> fixnum --> fixnum}
  S B I N Acc -> (if (fx>= I N)
                     Acc
                     (let C (buffer-loop.valid-span S)
                          _ (shen-jit.u8! B I 42)
                          D (fx- (buffer-loop.span.hi C) (buffer-loop.span.lo C))
                       (buffer-guarded.span-after-write S B (fx+ I 1) N (fx+ Acc D)))))

\\ Three values computed before the loop would leave too few registers for the sum after them: the loop
\\ is made again computing them each round, and stays in registers.
(define buffer-guarded.span-many {buffer-loop.span --> buffer.storage --> fixnum --> fixnum --> fixnum --> fixnum}
  S B I N Acc
  -> (if (fx>= I N)
         Acc
         (let C (buffer-loop.valid-span S)
              Hi (buffer-loop.span.hi C)
              Lo (buffer-loop.span.lo C)
              X (fx+ (fx- Hi Lo) (fx+ (fx+ Hi Lo) (fx* Hi 3)))
           (buffer-guarded.span-many S B (fx+ I 1) N
             (fx+ Acc (fx+ X (fx+ (shen-jit.u8 B I)
                                  (fx+ (shen-jit.u8 B (fx+ I 1))
                                       (fx+ (shen-jit.u8 B (fx+ I 2))
                                            (fx+ (shen-jit.u8 B (fx+ I 3))
                                                 (fx+ (shen-jit.u8 B (fx+ I 4)) (shen-jit.u8 B (fx+ I 5)))))))))))))

\\ A difference of fields that is a store's index, which the store computes unchecked, its own test
\\ raising after the value stored is computed: it stays in the loop.
(define buffer-guarded.span-index {buffer-loop.span --> buffer.storage --> buffer.storage --> fixnum --> fixnum --> fixnum}
  S B B2 I N -> (if (fx>= I N)
                    I
                    (let C (buffer-loop.valid-span S)
                         _ (shen-jit.u8! B (fx- (buffer-loop.span.hi C) (buffer-loop.span.lo C))
                                         (let _ (shen-jit.u8! B2 0 42) 1))
                      (buffer-guarded.span-index S B B2 (fx+ I 1) N))))

\\ A field plus 1 among the loop's own arguments, which read bytes at that field too: the sum is
\\ unchecked there, the read raising for a field past the end, so it stays in the loop.
(define buffer-guarded.span-next {buffer-loop.span --> buffer.storage --> buffer.storage --> fixnum --> fixnum --> fixnum --> fixnum}
  S B B2 I N J -> (if (fx>= I N)
                      J
                      (let C (buffer-loop.valid-span S)
                        (buffer-guarded.span-next S B B2 (fx+ I 1) N
                          (fx+ J (fx+ (fx+ (buffer-loop.span.hi C) 1)
                                      (let _ (shen-jit.u8! B2 0 42) (shen-jit.u8 B (buffer-loop.span.hi C)))))))))
