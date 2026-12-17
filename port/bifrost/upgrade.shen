(target "sys.shen")

(insert-after lua-upgrade-append append)
(define lua-upgrade-append
  -> (= (append [a b] [c]) [a b c]))

(insert-after lua-upgrade-map map)
(define lua-upgrade-map
  -> (= (map (/. X (+ X 2)) [1 2]) [3 4]))

(insert-after lua-upgrade-hash hash)
(define lua-upgrade-hash
  -> (let H (hash "shen-lua" 97)
       (and (> H 0) (and (< H 97) (= H (hash "shen-lua" 97))))))

(insert-after (call if) lua-upgrade-map)
(if (and (lua-upgrade-append) (and (lua-upgrade-map) (lua-upgrade-hash)))
    (output "BIFROST-PASS shen-lua ~A~%" (version))
    (simple-error "shen-lua kernel contract failed"))
