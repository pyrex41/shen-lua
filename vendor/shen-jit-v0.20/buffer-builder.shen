(shen.x.namespace buffer
  (use option)
  (use shen-jit)
  (shadow index length)
  (export append! append-byte! append-string! builder builder-length finish)

(define builder
  {fixnum --> builder}
  Limit ->
    (let N (index Limit)
      (:builder
        limit <- N
        storage <- (option.some (new 0))
        length <- 0)))

(define open-storage
  {(option.t view) --> view}
  [View] -> View
  [] -> (error "buffer: not an open builder"))

(define builder-view
  {builder --> view}
  B -> (if (builder? B)
           (open-storage (builder.storage B))
           (error "buffer: not an open builder")))

(define builder-length
  {builder --> fixnum}
  B -> (do (builder-view B) (builder.length B)))

\\ A builder's storage is a view it made with new and keeps to itself until finish, so what it reads
\\ and writes there needs no check: only what comes from outside, the byte and the view appended, does.
\\ The test for room is apart from the growth, so that it inlines into each append, which nearly always
\\ has room: called, it took an eighth of an append-byte!.
(define builder-reserve
  {builder --> view --> fixnum --> view}
  B Old Need -> (if (fx<= Need (unchecked-length Old)) Old (builder-grow B Old Need)))

(define builder-grow
  {builder --> view --> fixnum --> view}
  B Old Need ->
    (let Cap (unchecked-length Old)
         Limit (builder.limit B)
         Grow (if (= Cap 0) (if (fx< Limit 256) Limit 256)
                  (fx+ Cap (if (fx< Cap (fx- Limit Cap)) Cap (fx- Limit Cap))))
         Next (new (if (fx> Need Grow) Need Grow))
         _ (copy-into! Next 0 Old 0 (builder.length B))
      (do (builder.storage-> B (option.some Next)) Next)))

(define append!
  {builder --> view --> builder}
  B V ->
    (let Old (builder-view B)
         From (check V)
         N (unchecked-length From)
         At (builder.length B)
         _ (if (fx<= N (fx- (builder.limit B) At)) true (error "buffer: builder exceeds byte limit"))
         End (fx+ At N)
         Out (builder-reserve B Old End)
         _ (unchecked-copy-into! Out At From 0 N)
      (builder.length-> B End)))

(define append-byte!
  {builder --> fixnum --> builder}
  B Byte ->
    (let Old (builder-view B)
         Value (shen-jit.bit-or Byte 0)
         _ (if (and (fx>= Value 0) (fx<= Value 255)) true (error "buffer: invalid byte"))
         At (builder.length B)
         _ (if (fx< At (builder.limit B)) true (error "buffer: builder exceeds byte limit"))
         End (fx+ At 1)
         Out (builder-reserve B Old End)
         _ (unchecked-u8-> Out At Value)
      (builder.length-> B End)))

\\ The bytes of Text from Start to End, appended as a view of them would be, without the copy that
\\ making one takes, as a string is no view's storage.
(define append-string!
  {builder --> string --> fixnum --> fixnum --> builder}
  B Text Start End ->
    (let Old (builder-view B)
         From (text-source Text)
         _ (if (and (fx<= 0 Start) (fx<= Start End) (fx<= End (shen-jit.bytes-length From))) true
               (error "buffer: ~S to ~S is no range of the string" Start End))
         N (fx- End Start)
         At (builder.length B)
         _ (if (fx<= N (fx- (builder.limit B) At)) true (error "buffer: builder exceeds byte limit"))
         Out (builder-reserve B Old (fx+ At N))
         _ (shen-jit.copy-bytes (view.owner Out) (fx+ (view.start Out) At) From Start N)
      (builder.length-> B (fx+ At N))))

(define finish
  {builder --> view}
  B ->
    (let Old (builder-view B)
         Out (slice Old 0 (builder.length B))
      (do (builder.storage-> B (option.none)) Out)))

)
