\\ Typed client checks for lib/regex (loaded under (tc +) and (optimise +)).
\\   build/shen-jit eval -m regex -e '(tc +)' -e '(optimise +)' -e '(load "tests/regex_typed.shen")'

(define regex-typed.string-api
  {--> boolean}
  -> (let R (regex.compile "^([a-z]+)=([0-9]+)$")
          Caps (regex.captures-string R "key=99")
          Parts (regex.split-string (regex.compile ",") "a,b,c" 10)
          Repl (regex.replace-all-string (regex.compile "[0-9]+") "a1b2" "X" 10)
       (and (regex.regex? R)
            (regex.dfa? R)
            (= (regex.capture-count R) 3)
            (regex.match-string? R "key=99")
            (not (regex.match-string? R "99=key"))
            (regex.contains-string? R "key=99")
            (= (regex.find-string R "key=99") (option.some (@p 0 6)))
            (= (regex.find-all-string (regex.compile "[0-9]+") "1 22 333" 5)
               [(@p 0 1) (@p 2 4) (@p 5 8)])
            (= Caps (option.some [(option.some (@p 0 6))
                                  (option.some (@p 0 3))
                                  (option.some (@p 4 6))]))
            (= Parts ["a" "b" "c"])
            (= Repl "aXbX"))))

(define regex-typed.combinators
  {--> boolean}
  -> (let Ident (regex.seq [(regex.alt [(regex.lower) (regex.lit "_")])
                            (regex.star (regex.alt [(regex.lower) (regex.digit) (regex.lit "_")]))])
          Pat (regex.seq [(regex.bos)
                          Ident
                          (regex.lit ":")
                          (regex.cap (regex.plus (regex.digit)))
                          (regex.eos)])
          R (regex.compile-pattern Pat)
          Parsed (regex.compile-pattern (regex.parse "[a-z]+"))
          V (buffer.from-string "x_1:42")
       (and (regex.match? R V)
            (regex.contains? Parsed V)
            (= (regex.find Parsed V) (option.some (@p 0 1)))
            (= (regex.find-from Parsed (buffer.from-string "12abc") 2) (option.some (@p 2 5)))
            (= (regex.captures R V)
               (option.some [(option.some (@p 0 6)) (option.some (@p 4 6))])))))

(define regex-typed.all
  {--> boolean}
  -> (and (regex-typed.string-api) (regex-typed.combinators)))
