\\ Run sealed under (optimise +): a typed loop over a view reads its bytes in registers, as the
\\ buffer's checks and accessors are typed (lib/buffer-typed.shen) and inline into it, and they
\\ still check the view and the index as before.
(set buffer-registers.passed 0)
(set buffer-registers.failed 0)

(define buffer-registers.check
  Name Expected Actual
  -> (if (= Expected Actual)
         (set buffer-registers.passed (+ 1 (value buffer-registers.passed)))
         (do (set buffer-registers.failed (+ 1 (value buffer-registers.failed)))
             (output "FAIL ~A: wanted ~S, got ~S~%" Name Expected Actual))))

(define buffer-registers.instructions
  F -> (let Code (hd (tl (tl (shen-jit.code F)))) (hd (tl (tl (tl (tl (tl Code))))))))

(define buffer-registers.has?
  _ [] -> false
  Op [[Op | _] | _] -> true
  Op [_ | Is] -> (buffer-registers.has? Op Is))

(define buffer-registers.calls?
  _ [] -> false
  F [[call-sealed _ _ F | _] | _] -> true
  F [_ | Is] -> (buffer-registers.calls? F Is))

(define buffer-registers.error
  F -> (trap-error (do (thaw F) none) (/. E (error-to-string E))))

\\ The instructions after a loop's head, and whether some inlines F.
(define buffer-registers.reads-field?
  [] -> false
  [[prim _ shen-jit.field | _] | _] -> true
  [_ | Is] -> (buffer-registers.reads-field? Is))

(define buffer-registers.loops?
  Is -> (element? loop (map (fn hd) Is)))

(define buffer-registers.in-loop
  [] -> []
  [[loop _] | Is] -> Is
  [_ | Is] -> (buffer-registers.in-loop Is))

\\ A loop's first round, from its head to its first again.
(define buffer-registers.first-round
  Is -> (buffer-registers.until-again (buffer-registers.in-loop Is)))

(define buffer-registers.until-again
  [] -> []
  [[again _] | _] -> []
  [I | Is] -> [I | (buffer-registers.until-again Is)])

(define buffer-registers.inlines?
  _ [] -> false
  F [[inline F | _] | _] -> true
  F [_ | Is] -> (buffer-registers.inlines? F Is))

(tc +)
(load "tests/buffer_loop.shen")
(tc -)

(let Is (buffer-registers.instructions buffer-loop.sum)
  (buffer-registers.check "a byte read in registers, with nothing called" [true false false]
    [(buffer-registers.has? word-load8 Is) (buffer-registers.calls? buffer.u8 Is)
     (buffer-registers.calls? buffer.check Is)]))
(let V (buffer.from-string "abc")
  (do (buffer-registers.check "the sum" 294 (buffer-loop.sum V 0 (buffer.length V) 0))
      (buffer-registers.check "past the end" "buffer: range 3 + 1 exceeds 3 bytes"
        (buffer-registers.error (freeze (buffer-loop.sum V 0 4 0))))
      (buffer-registers.check "a slice" 197 (let S (buffer.slice V 1 2) (buffer-loop.sum S 0 2 0)))
      (buffer-registers.check "a negative index" "buffer: -1 is not a nonnegative index"
        (buffer-registers.error (freeze (buffer.u8 V -1))))))

\\ The view's check runs once, before the loop, and only if the loop goes round: a view that is not
\\ whole raises as it did in the first round, and goes unchecked where no round reads it.
(let Is (buffer-registers.instructions buffer-loop.sum)
  (buffer-registers.check "the view checked before the loop, not in it, and its fields and length computed there"
    [true false false true false]
    [(buffer-registers.inlines? buffer.check Is) (buffer-registers.inlines? buffer.check (buffer-registers.in-loop Is))
     (buffer-registers.reads-field? (buffer-registers.in-loop Is))
     (buffer-registers.has? fix- Is) (buffer-registers.has? fix- (buffer-registers.in-loop Is))]))
(let Is (buffer-registers.instructions buffer-loop.sum16)
  (buffer-registers.check "a loop stepping by 2, checked before it" [true false false 50374]
    [(buffer-registers.loops? Is) (buffer-registers.inlines? buffer.check (buffer-registers.in-loop Is))
     (buffer-registers.reads-field? (buffer-registers.in-loop Is))
     (buffer-loop.sum16 (buffer.from-string "abcd") 0 4 0)]))
(let Is (buffer-registers.instructions buffer-loop.typed-again)
  (buffer-registers.check "a branch that tests the type again reads its fields in the loop" [false true 297]
    [(buffer-registers.inlines? buffer.check (buffer-registers.in-loop Is))
     (buffer-registers.reads-field? (buffer-registers.in-loop Is))
     (buffer-loop.typed-again (buffer.from-string "abc") 0 3 0)]))
(let Short (buffer.make (shen-jit.bytes 2) 0 3)
  (do (buffer-registers.check "a view longer than its storage" "buffer: backing storage is shorter than the view"
        (buffer-registers.error (freeze (buffer-loop.sum Short 0 3 0))))
      (buffer-registers.check "not a view" "buffer: 42 is not a view"
        (buffer-registers.error (freeze (buffer-loop.sum 42 0 3 0))))
      (buffer-registers.check "no round, no check" 7 (buffer-loop.sum Short 3 3 7))))
(let W (buffer.new 3)
     Is (buffer-registers.instructions buffer-loop.marked)
  (do (buffer-registers.check "a check after a write stays in the loop" [true true]
        [(buffer-registers.inlines? buffer.check Is) (buffer-registers.inlines? buffer.check (buffer-registers.in-loop Is))])
      (buffer-registers.check "and raises after it" "buffer: backing storage is shorter than the view"
        (buffer-registers.error (freeze (buffer-loop.marked W (buffer.make (shen-jit.bytes 1) 0 3) 0 3 0))))
      (buffer-registers.check "the write made first" 1 (buffer.u8 W 0))
      (buffer-registers.check "both read and written" 294
        (buffer-loop.marked W (buffer.from-string "abc") 0 3 0))))
(let V (buffer.new 4)
     Is (buffer-registers.instructions buffer-loop.fill)
  (do (buffer-registers.check "a check before a write, out of the loop" [true false]
        [(buffer-registers.inlines? buffer.check Is) (buffer-registers.inlines? buffer.check (buffer-registers.in-loop Is))])
      (buffer-registers.check "written" [4 7 7] [(buffer-loop.fill V 0 4 7) (buffer.u8 V 0) (buffer.u8 V 3)])
      (buffer-registers.check "past the end, after the writes before it" ["buffer: range 4 + 1 exceeds 4 bytes" 9]
        [(buffer-registers.error (freeze (buffer-loop.fill V 2 5 9))) (buffer.u8 V 3)])))

\\ Where the index is below the view's length and the loop's end, tested once a round against their
\\ least, computed before the loop, a round reads or writes without its own test of the index, nor
\\ the code that raises; elsewhere it runs as before.
(let V (buffer.from-string "abc")
     Sum (buffer-registers.first-round (buffer-registers.instructions buffer-loop.sum))
     Fill (buffer-registers.first-round (buffer-registers.instructions buffer-loop.fill))
  (do (buffer-registers.check "a round without its test of the index"
        [true false false true false false]
        [(buffer-registers.has? word-load8 Sum) (buffer-registers.inlines? buffer.below? Sum)
         (buffer-registers.inlines? buffer.outside Sum)
         (buffer-registers.has? fix-store8 Fill) (buffer-registers.inlines? buffer.below? Fill)
         (buffer-registers.inlines? buffer.outside Fill)])
      (buffer-registers.check "past the end from the start, at a negative start, and no round at a negative end"
        ["buffer: range 5 + 1 exceeds 3 bytes" "buffer: -1 is not a nonnegative index" 7]
        [(buffer-registers.error (freeze (buffer-loop.sum V 5 6 0)))
         (buffer-registers.error (freeze (buffer-loop.sum V -1 2 0))) (buffer-loop.sum V 0 -2 7)])
      (buffer-registers.check "an end past the greatest length"
        "buffer: range 3 + 1 exceeds 3 bytes" (buffer-registers.error (freeze (buffer-loop.sum V 0 2305843009213693951 0))))
      (buffer-registers.check "an index that goes down, past the start" "buffer: -1 is not a nonnegative index"
        (buffer-registers.error (freeze (buffer-loop.down V 2 3 0))))
      (let H (buffer.from-string (make-string "~A~A~A" (n->string 1) (n->string 2) (n->string 9)))
        (buffer-registers.check "an index that steps by what it reads, past the end" [2 1 "buffer: range 3 + 1 exceeds 3 bytes"]
          [(buffer-loop.hop H 0 3 0) (buffer-loop.hop H 0 1 0) (buffer-registers.error (freeze (buffer-loop.hop H 0 10 0)))]))))

\\ An index that goes down to a floor the head tests steps before the read, unchecked: the check goes
\\ before the loop. Where the floor may be the least fixnum, the step stays checked, and raises first.
(let V (buffer.from-string "abc")
     Short (buffer.make (shen-jit.bytes 1) 0 3)
     Back (buffer-registers.in-loop (buffer-registers.instructions buffer-loop.back))
     To (buffer-registers.in-loop (buffer-registers.instructions buffer-loop.back-to))
     From (buffer-registers.in-loop (buffer-registers.instructions buffer-loop.back-from))
  (do (buffer-registers.check "a check before a step down, out of the loop" [false true false false true false true]
        [(buffer-registers.inlines? buffer.check Back) (buffer-registers.has? word- Back)
         (buffer-registers.has? fix- Back) (buffer-registers.inlines? buffer.check To)
         (buffer-registers.has? word- To) (buffer-registers.inlines? buffer.check From)
         (buffer-registers.has? fix- From)])
      (buffer-registers.check "read down to the floor" [294 294 7 294]
        [(buffer-loop.back V 2 0) (buffer-loop.back-to V 0 3 0) (buffer-loop.back V -1 7)
         (buffer-loop.back-from V 0 2 0)])
      (buffer-registers.check "past either end, and a short view only where a round runs"
        ["buffer: range 3 + 1 exceeds 3 bytes" "buffer: -1 is not a nonnegative index"
         "buffer: backing storage is shorter than the view" 5]
        [(buffer-registers.error (freeze (buffer-loop.back V 3 0)))
         (buffer-registers.error (freeze (buffer-loop.back-to V -2 3 0)))
         (buffer-registers.error (freeze (buffer-loop.back Short 0 0))) (buffer-loop.back Short -1 5)])
      (let Least (- -2305843009213693951 1)
        (buffer-registers.check "a step down from the least fixnum raises first" "integer overflow"
          (buffer-registers.error (freeze (buffer-loop.back-from V Least Least 0)))))))

\\ A step that may leave the fixnums before the check runs before the loop, then the check; a round
\\ falls through the test of 0, turned round.
(let V (buffer.from-string "abc")
     Short (buffer.make (shen-jit.bytes 1) 0 3)
     Least (- -2305843009213693951 1)
     Is (buffer-registers.instructions buffer-loop.count-down)
     In (buffer-registers.in-loop Is)
  (do (buffer-registers.check "a check after a step that may raise, out of the loop" [true false true false]
        [(buffer-registers.inlines? buffer.check Is) (buffer-registers.inlines? buffer.check In)
         (buffer-registers.has? word-unless-u>= In) (buffer-registers.has? word-unless= In)])
      (buffer-registers.check "counted down to 0" [294 7] [(buffer-loop.count-down V 3 0) (buffer-loop.count-down V 0 7)])
      (buffer-registers.check "past either end, a short view only where a round runs, and a step first"
        ["buffer: range 3 + 1 exceeds 3 bytes" "buffer: -2 is not a nonnegative index"
         "buffer: backing storage is shorter than the view" 5 "integer overflow"]
        [(buffer-registers.error (freeze (buffer-loop.count-down V 4 0)))
         (buffer-registers.error (freeze (buffer-loop.count-down V -1 0)))
         (buffer-registers.error (freeze (buffer-loop.count-down Short 1 0))) (buffer-loop.count-down Short 0 5)
         (buffer-registers.error (freeze (buffer-loop.count-down Short Least 0)))])))

\\ Where the index counts down, a round where it, or it less what the head's test leaves at or above 0,
\\ is below the view's length, tested once a round, reads without its own test, nor the code that
\\ raises; elsewhere it runs as before, and the step down is unchecked.
(let V (buffer.from-string "abc")
     Inner (buffer.make (shen-jit.string->bytes "xabcx") 1 4)
     Back (buffer-registers.first-round (buffer-registers.instructions buffer-loop.back))
     Down (buffer-registers.first-round (buffer-registers.instructions buffer-loop.count-down))
     Pairs (buffer-registers.first-round (buffer-registers.instructions buffer-loop.down-pairs))
  (do (buffer-registers.check "a round counting down without its test of the index"
        [true false false true false false false true true]
        [(buffer-registers.has? word-load8 Back) (buffer-registers.inlines? buffer.below? Back)
         (buffer-registers.inlines? buffer.outside Back)
         (buffer-registers.has? word-load8 Down) (buffer-registers.inlines? buffer.below? Down)
         (buffer-registers.inlines? buffer.outside Down) (buffer-registers.has? fix- Down)
         (buffer-registers.inlines? buffer.below? Pairs) (buffer-registers.has? word- Pairs)])
      (buffer-registers.check "read down, within a view inside its storage"
        [294 294 392 294 294 392]
        [(buffer-loop.back V 2 0) (buffer-loop.count-down V 3 0) (buffer-loop.down-pairs V 2 0)
         (buffer-loop.back Inner 2 0) (buffer-loop.count-down Inner 3 0) (buffer-loop.down-pairs Inner 2 0)])
      (buffer-registers.check "past the end, from the start or a round later"
        ["buffer: range 3 + 1 exceeds 3 bytes" "buffer: range 3 + 1 exceeds 3 bytes" "buffer: range 3 + 1 exceeds 3 bytes"
         "buffer: range 3 + 1 exceeds 3 bytes"]
        [(buffer-registers.error (freeze (buffer-loop.back Inner 3 0)))
         (buffer-registers.error (freeze (buffer-loop.count-down Inner 4 0)))
         (buffer-registers.error (freeze (buffer-loop.down-pairs Inner 3 0)))
         (buffer-registers.error (freeze (buffer-loop.down-pairs V 4 0)))])))

\\ Where the index is below where the last 16- or 32-bit field of the view starts, and below the loop's
\\ end, tested once a round, a round reads without its own tests of the index; a view shorter than a
\\ field leaves no such round.
(let V (buffer.from-string "abcdefg")
     Sum16 (buffer-registers.first-round (buffer-registers.instructions buffer-loop.sum16))
     Sum32 (buffer-registers.first-round (buffer-registers.instructions buffer-loop.sum32))
  (do (buffer-registers.check "a round over 16- and 32-bit fields without its test of the index"
        [true false false true false false]
        [(buffer-registers.has? word-load16 Sum16) (buffer-registers.inlines? buffer.below? Sum16)
         (buffer-registers.inlines? buffer.outside Sum16)
         (buffer-registers.has? word-load32 Sum32) (buffer-registers.inlines? buffer.below? Sum32)
         (buffer-registers.inlines? buffer.outside Sum32)])
      (buffer-registers.check "16- and 32-bit fields read" [76332 1633837924 0]
        [(buffer-loop.sum16 V 0 6 0) (buffer-loop.sum32 V 0 4 0) (buffer-loop.sum16 (buffer.from-string "") 0 0 0)])
      (buffer-registers.check "past the end, a view shorter than a field, and a negative index"
        ["buffer: range 6 + 2 exceeds 7 bytes" "buffer: range 4 + 4 exceeds 7 bytes" "buffer: range 0 + 2 exceeds 1 bytes"
         "buffer: range 0 + 2 exceeds 0 bytes" "buffer: range 0 + 4 exceeds 3 bytes" "buffer: -2 is not a nonnegative index"]
        [(buffer-registers.error (freeze (buffer-loop.sum16 V 0 7 0)))
         (buffer-registers.error (freeze (buffer-loop.sum32 V 0 8 0)))
         (buffer-registers.error (freeze (buffer-loop.sum16 (buffer.from-string "a") 0 2 0)))
         (buffer-registers.error (freeze (buffer-loop.sum16 (buffer.from-string "") 0 2 0)))
         (buffer-registers.error (freeze (buffer-loop.sum32 (buffer.from-string "abc") 0 1 0)))
         (buffer-registers.error (freeze (buffer-loop.sum16 V -2 2 0)))])))

(buffer-registers.check "a field as wide as the greatest fixnum and one" [0 "buffer-loop: no such field"]
  [(buffer-loop.sum-widest (buffer.from-string "ab") 0 0 0)
   (buffer-registers.error (freeze (buffer-loop.sum-widest (buffer.from-string "ab") 0 1 0)))])

(let Is (buffer-registers.instructions buffer-loop.pairs)
  (buffer-registers.check "two reads of one view a round, both checks and lengths out of the loop" [false false 194]
    [(buffer-registers.inlines? buffer.check (buffer-registers.in-loop Is))
     (buffer-registers.has? fix- (buffer-registers.in-loop Is))
     (buffer-loop.pairs (buffer.from-string "ab") 0 1 0)]))
(let Is (buffer-registers.instructions buffer-loop.mark-zeros)
     D (buffer-loop.door.make false)
  (buffer-registers.check "a loop that writes into an object keeps its check" [true true 3 false]
    [(buffer-registers.loops? Is) (buffer-registers.inlines? buffer.check (buffer-registers.in-loop Is))
     (buffer-loop.mark-zeros (buffer.from-string "abc") 0 3 D) (buffer-loop.door.open D)]))
(buffer-registers.check "a loop inlined whose view changes reads its own" 416
  (buffer-loop.with-ends (buffer.from-string "aaaa") (buffer.from-string "zzzzzzz") 0 4 0))

\\ A check that a call can change is checked again after that call, on a way out.
(shen-jit.guard buffer-loop.open-door)
(shen-jit.guard buffer-loop.named)
(shen-jit.guard buffer-loop.valid-span)
(tc +)
(load "tests/buffer_guarded.shen")
(tc -)
(let Is (buffer-registers.instructions buffer-guarded.walk)
  (buffer-registers.check "a check after a call stays" [true true "door: closed"]
    [(buffer-registers.loops? Is) (buffer-registers.inlines? buffer-loop.open-door (buffer-registers.in-loop Is))
     (buffer-registers.error (freeze (buffer-guarded.walk (buffer-loop.door.make true) (shen-jit.bytes 8) 0 5 0)))]))
(buffer-registers.check "a field read after a call sees what the call changed" 100
  (buffer-guarded.names (buffer-loop.tag.make "old") (shen-jit.bytes 8) 0 5 0))
(let Is (buffer-registers.instructions buffer-guarded.span-sum)
     Good (buffer-loop.span.make 3 10)
     Bad (buffer-loop.span.make -1 2305843009213693951)
  (buffer-registers.check "unconditional invariant diff hoisted, non-speculative on 0 rounds"
    [true false 28 7 "integer overflow"]
    [(buffer-registers.has? fix- Is) (buffer-registers.has? fix- (buffer-registers.in-loop Is))
     (buffer-guarded.span-sum Good 0 4 0)
     (buffer-guarded.span-sum Bad 0 0 7)
     (buffer-registers.error (freeze (buffer-guarded.span-sum Bad 0 1 0)))]))
(let Is (buffer-registers.instructions buffer-guarded.span-branch)
     Bad (buffer-loop.span.make -1 2305843009213693951)
  (buffer-registers.check "conditional invariant diff stays in the loop"
    [true 9 "integer overflow"]
    [(buffer-registers.has? fix- (buffer-registers.in-loop Is))
     (buffer-guarded.span-branch Bad 0 1 9)
     (buffer-registers.error (freeze (buffer-guarded.span-branch Bad 0 2 0)))]))
(let Is (buffer-registers.instructions buffer-guarded.span-after-write)
     B (shen-jit.bytes 4)
     Bad (buffer-loop.span.make -1 2305843009213693951)
  (buffer-registers.check "invariant diff after a write stays in the loop and runs after the write"
    [true "integer overflow" 42]
    [(buffer-registers.has? fix- (buffer-registers.in-loop Is))
     (buffer-registers.error (freeze (buffer-guarded.span-after-write Bad B 0 1 0)))
     (shen-jit.u8 B 0)]))
(let Is (buffer-registers.instructions buffer-guarded.span-many)
  (buffer-registers.check "values that would leave too few registers stay in the loop, in registers"
    [true true true 400]
    [(buffer-registers.loops? Is) (buffer-registers.has? word-load8 Is)
     (buffer-registers.has? fix- (buffer-registers.in-loop Is)) (buffer-guarded.span-many (buffer-loop.span.make 2 20) (shen-jit.bytes 16) 0 4 0)]))
(let Is (buffer-registers.instructions buffer-guarded.span-index)
     B (shen-jit.bytes 4)
     B2 (shen-jit.bytes 4)
     Bad (buffer-loop.span.make -1 2305843009213693951)
  (buffer-registers.check "a store's index stays in the loop, raising after the value stored"
    [true 2 1 "bytes: 2305843009213693952 is not a valid index" 42]
    [(buffer-registers.has? word- (buffer-registers.in-loop Is))
     (buffer-guarded.span-index (buffer-loop.span.make 1 3) B (shen-jit.bytes 4) 0 2) (shen-jit.u8 B 2)
     (buffer-registers.error (freeze (buffer-guarded.span-index Bad B B2 0 1))) (shen-jit.u8 B2 0)]))
(let Is (buffer-registers.instructions buffer-guarded.span-next)
     B (shen-jit.bytes 4)
     B2 (shen-jit.bytes 4)
     Bad (buffer-loop.span.make 0 2305843009213693951)
  (buffer-registers.check "a sum among the loop's arguments stays in the loop, raising at the read"
    [true 6 "bytes: 2305843009213693951 is not a valid index" 42]
    [(buffer-registers.loops? Is)
     (buffer-guarded.span-next (buffer-loop.span.make 0 2) B (shen-jit.bytes 4) 0 2 0)
     (buffer-registers.error (freeze (buffer-guarded.span-next Bad B B2 0 1 0))) (shen-jit.u8 B2 0)]))
(let Is (buffer-registers.instructions buffer.equal?)
  (buffer-registers.check "views compared in a loop, without a call for each byte" [true false]
    [(buffer-registers.loops? Is) (buffer-registers.calls? buffer.equal-range? Is)]))
(buffer-registers.check "a check takes one argument" "shen-jit.guard: buffer-registers.check is no function of one argument"
  (buffer-registers.error (freeze (shen-jit.guard buffer-registers.check))))

(output "~A passed, ~A failed~%" (value buffer-registers.passed) (value buffer-registers.failed))
