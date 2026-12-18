\\ What the code that defcodec makes calls, beside buffer, result and word: loaded under (tc -), with
\\ the types it is declared to have.

\\ A switch's value as the codec of its alternative, which only code made by defcodec does, once that
\\ alternative's test has held: this kernel adds what a test proves of a value only for a clause's
\\ guard, and a datatype rule that narrows a union to its member would loop with the union's own.
(define codec.%cast
  X -> X)

(declare codec.%cast [A --> B])

\\ How many elements a list has, as a fixnum, which typed code compares.
(define codec.count
  L -> (length L))

(declare codec.count [[list A] --> fixnum])

\\ What a definition that a caller outside the codec reaches says of a range outside its view, where
\\ refine does not check it.
(define codec.refuse
  F Offset End V -> (error "~A: ~A to ~A is outside a view of ~A bytes" F Offset End (buffer.length V)))

(declare codec.refuse [symbol --> [fixnum --> [fixnum --> [buffer.view --> A]]]])

\\ What begins and ends what defcodec makes: that each codec the declaration names has loaded, and that
\\ this one has.
(define codec.%needs
  C E -> (if (shen-jit.property E codec.loaded false) C (error "defcodec: ~A names ~A, whose declaration did not load" C E)))

(declare codec.%needs [symbol --> [symbol --> symbol]])

(define codec.%loaded
  C -> (do (put C codec.loaded true) C))

(declare codec.%loaded [symbol --> symbol])
