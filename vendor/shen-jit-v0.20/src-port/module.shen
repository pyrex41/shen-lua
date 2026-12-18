\\ Modules (docs/modules.md). A module is described by a file NAME.shenmod, which holds one form:
\\
\\   (shen.module
\\     (version 1)
\\     (name http/server)
\\     (requires buffer io http/response)
\\     (requires-features shen-jit/ffi)
\\     (sources tc- "server.shen"))
\\
\\ (module.use Names) loads each named module once, those it requires first. A name resolves to
\\ the first directory of (module.path) holding NAME.shenmod, a slash in the name being one in
\\ the path, and the sources are relative to the descriptor, each loaded with typechecking on
\\ after tc+ and off after tc-; the caller's setting comes back afterwards. A feature required is
\\ one the kernel's features extension lists. Loading a module only reads and evaluates its
\\ sources, as load does, so only the builder can.

(shen.x.namespace shen-jit.module
  (use module)
  (use shen)
  (use shen-jit)
  (use type-errors)
  (externals [type-errors input version name requires requires-features sources extension shen-jit tc+ tc- *hush* *home-directory* *os*
    read-from-string-unprocessed module use path set-path loaded main typed list symbol string -->])

(define initialise
  -> (do (set *checking-file* "")
         (set *failure-goals* [])
         (set *type-failure* [])
         (set *checking-input* "")
         (set *track-sources* false)
         (set *origin* [])
         (shen.x.namespaces.publish module
           [[use | module.use] [load | module.load] [path | module.path] [set-path | module.set-path]
            [loaded | module.loaded]])
         (map (/. F (systemf F)) [module.use module.load module.path module.set-path module.loaded])
         (declare module.use [[list symbol] --> [list symbol]])
         (declare module.load [string --> [list symbol]])
         (declare module.path [--> [list string]])
         (declare module.set-path [[list string] --> [list string]])
         (declare module.loaded [--> [list symbol]])))

\\ The modules loaded, the last first.
(define loaded-list
  -> (trap-error (value *loaded*) (/. E [])))

(define module.loaded
  -> (reverse (loaded-list)))

\\ The directories searched, in order: those set, or else those the executable gives each run
\\ (main.c): SHEN_JIT_PATH's, then the installation's lib/.
(define module.path
  -> (let Roots (trap-error (value *roots*) (/. E none))
       (if (= Roots none) (trap-error (value shen-jit.*module-roots*) (/. E [])) Roots)))

(define module.set-path
  Roots -> (set *roots* Roots) where (strings? Roots)
  Roots -> (error "module.set-path: ~S is not a list of directories" Roots))

(define strings?
  [] -> true
  [S | Ss] -> (strings? Ss) where (string? S)
  _ -> false)

\\ The modules newly loaded, in order.
(define module.use
  Names -> (in-modules (freeze (do (map (/. Name (use-name Name [])) (names Names)) skip))))

\\ The module a descriptor's path names, wherever it is, with its directory put first in the
\\ path for the modules it requires.
(define module.load
  Path -> (let Dir (directory Path)
               _ (module.set-path [Dir | (remove Dir (module.path))])
            (in-modules (freeze (load-path Path [] [])))))

\\ Runs Load with paths taken as they are, and gives the modules it loaded.
(define in-modules
  Load -> (let Before (loaded-list)
               _ (without-home-directory Load)
            (difference (reverse (loaded-list)) Before)))

\\ File opens by the loader use the process directory even if a source called cd.
(define without-home-directory
  F -> (let Home (value *home-directory*)
         (shen-jit.finally (freeze (do (set *home-directory* "") (thaw F)))
                           (freeze (set *home-directory* Home)))))

(define names
  Name -> [Name] where (symbol? Name)
  Names -> Names where (symbols? Names)
  Names -> (error "module.use: ~S is not a module's name, or a list of them" Names))

(define symbols?
  [] -> true
  [S | Ss] -> (symbols? Ss) where (symbol? S)
  _ -> false)

(define use-name
  Name _ -> (already-loaded Name) where (element? Name (loaded-list))
  Name Chain -> (error "module: ~A requires itself, through ~A" Name (chain-text (reverse [Name | Chain])))
      where (element? Name Chain)
  Name Chain -> (load-path (descriptor-path Name) [Name] Chain))

\\ A build must load its graph in the requested compilation mode. Modules loaded during this
\\ build can be shared; ones inherited from its image cannot be compiled again by loading them.
(define build-preloaded
  -> (trap-error (value *build-preloaded*) (/. E [])))

(define already-loaded
  Name -> (if (element? Name (build-preloaded))
              (error "build: module ~A is already loaded; build from an image without it" Name)
              skip))

(define chain-text
  [Name] -> (str Name)
  [Name | Names] -> (cn (str Name) (cn " -> " (chain-text Names))))

(define descriptor-path
  Name -> (let File (cn (str Name) ".shenmod")
               Roots (module.path)
            (without-home-directory (freeze (path-in File Roots Roots)))))

(define path-in
  File [] Roots -> (error "module: no ~A in ~S" File Roots)
  File [Root | More] Roots -> (let Path (cn Root (cn "/" File))
                                (if (exists? Path) Path (path-in File More Roots))))

(define exists?
  Path -> (trap-error (do (close (open Path in)) true) (/. E false)))

\\ Expected holds the requested name, or [] for a descriptor given by its path. A
\\ module that a source uses while that module loads, itself or one requiring it, is refused, as
\\ requiring it would be.
(define load-path
  Path Expected Chain
  -> (let Fields (descriptor Path)
          Name (the-name Fields Path Expected)
          Loading (loading-list)
       (cond ((element? Name (loaded-list)) (already-loaded Name))
             ((element? Name Loading) (error "module: ~A is used while it loads" Name))
             (true (let Defined (definition-log)
                        Library (trap-error (value *library*) (/. E false))
                     (shen-jit.finally (freeze (do (set *loading* [Name | Loading])
                                                   (set *defined* [])
                                                   (set *library* (library? Path))
                                                   (load-module Name Fields Path Chain)))
                                       (freeze (do (unsealed-unless-loaded Name (definition-log))
                                                   (set *loading* Loading)
                                                   (set *defined* Defined)
                                                   (set *library* Library)))))))))

\\ Whether the descriptor at Path is a library that comes with Shen/JIT, under the installation's
\\ lib/, the last two roots main.c gives. What such a library defines keeps no KLambda for ps, as
\\ the kernel's definitions keep none (shen.record-kl in shen-jit.kl); a program's own modules
\\ keep theirs.
(define library?
  Path -> (let Roots (reverse (trap-error (value shen-jit.*module-roots*) (/. E [])))
            (and (cons? Roots) (cons? (tl Roots))
                 (or (starts? (cn (hd Roots) "/") Path) (starts? (cn (hd (tl Roots)) "/") Path)))))

(define starts?
  "" _ -> true
  (@s C S) (@s C T) -> (starts? S T)
  _ _ -> false)

\\ The runtime adds each name it seals to the innermost module's list. False disables recording.
(define definition-log
  -> (trap-error (value *defined*) (/. E false)))

\\ A module whose load failed leaves what it defined unsealed, as a typed module and what it requires
\\ load sealed, so that the next try, which loads it again from the start, can redefine it.
(define unsealed-unless-loaded
  Name Defined -> (if (and (cons? Defined) (not (element? Name (loaded-list))))
                     (map (/. F (shen-jit.sealing F)) Defined)
                     skip))

\\ A typed module, (typed), loads what it requires sealed, and its sources sealed and under
\\ (optimise +), so that what typechecks compiles with its types and its calls are direct
\\ (docs/modules.md). A library that comes with Shen/JIT loads its sources sealed wherever it loads,
\\ so that typed code over it inlines its calls whichever module loaded it first.
(define load-module
  Name Fields Path Chain
  -> (let Requires (optional requires Fields)
          Typed (cons? (assoc typed Fields))
          _ (require-features (optional requires-features Fields) Name)
          _ (sealed-if Typed (freeze (map (/. Required (use-name Required [Name | Chain])) Requires)))
          _ (set *requires* [[Name | Requires] | (requires-list)])
       (load-sources Name (sources-of Fields Path) Typed (library? Path) (optional extension Fields))))

\\ F, sealed if Sealed, then with sealing as it was, however F ends.
(define sealed-if
  false F -> (thaw F)
  true F -> (let Sealing (sealing)
              (shen-jit.finally (freeze (do (shen-jit.seal +) (thaw F)))
                                (freeze (shen-jit.seal Sealing)))))

\\ Whether definitions are sealed now, as shen-jit.seal takes it.
(define sealing
  -> (if (shen-jit.sealed? (gensym probe)) + -))

\\ The modules loading now, the innermost first.
(define loading-list
  -> (trap-error (value *loading*) (/. E [])))

\\ What each module loaded requires, the last loaded first.
(define requires-list
  -> (trap-error (value *requires*) (/. E [])))

(define the-name
  Fields Path Expected
  -> (let Name (hd (field name Fields Path))
       (if (or (empty? Expected) (= Expected [Name]))
           Name
           (error "module: ~A names ~A, not ~A" Path Name (hd Expected)))))

(define require-features
  [] _ -> skip
  [Feature | Features] Name -> (require-features Features Name)
      where (element? Feature (shen.x.features.current))
  [Feature | _] Name -> (error "module: ~A requires the feature ~A, which this build lacks" Name Feature))

\\ The descriptor's fields, checked: (version 1), (name Symbol) and (sources ...) once each,
\\ (requires ...) and (requires-features ...) of symbols, (main Function), the entry point build
\\ takes, and (typed), at most once each, and any number of (extension Symbol ...),
\\ of which shen-jit can set the inference limit.
(define descriptor
  Path -> (let Text (without-home-directory (freeze (read-file-as-string Path)))
               Forms (read-from-string-unprocessed Text)
            (if (and (cons? Forms) (= (tl Forms) []) (cons? (hd Forms)) (= (hd (hd Forms)) shen.module))
                (checked (tl (hd Forms)) Path [])
                (error "module: ~A must hold one (shen.module ...) form" Path))))

(define checked
  [] Path Seen -> (do (map (/. Key (if (element? Key Seen) skip (error "module: ~A has no ~A" Path Key)))
                          [version name sources])
                      [])
  [[extension shen-jit [maxinferences N]] | Fields] Path Seen
    -> (if (element? extension Seen) (error "module: ~A gives the shen-jit extension twice" Path)
           [[extension N] | (checked Fields Path [extension | Seen])])
    where (and (integer? N) (>= N 0))
  [[extension shen-jit | Options] | _] Path _ ->
    (error "module: ~A expects (extension shen-jit (maxinferences N)) with a nonnegative integer, got ~S" Path Options)
  [[extension Id | _] | Fields] Path Seen -> (checked Fields Path Seen) where (symbol? Id)
  [[Key | Values] | Fields] Path Seen
  -> (if (element? Key Seen)
         (error "module: ~A gives ~A twice" Path Key)
         [[Key | (field-values Key Values Path)] | (checked Fields Path [Key | Seen])])
  [Field | _] Path _ -> (error "module: ~A has a field ~S that is not one" Path Field))

(define field-values
  version [1] _ -> [1]
  name [Name] _ -> [Name] where (symbol? Name)
  requires Names _ -> Names where (symbols? Names)
  requires-features Names _ -> Names where (symbols? Names)
  main [Main] _ -> [Main] where (symbol? Main)
  typed [] _ -> []
  sources Sources Path -> (sources-checked Sources Path) where (cons? Sources)
  Key Values Path -> (error "module: ~A has ~S, which is not a valid ~A" Path [Key | Values] Key))

\\ Each source after its mode, tc+ or tc-, which holds until the next.
(define sources-checked
  [Mode | Files] Path -> (sources-in Mode Files Path) where (element? Mode [tc+ tc-])
  Sources Path -> (error "module: ~A's sources must start with tc+ or tc-" Path))

(define sources-in
  _ [] _ -> []
  Mode [Mode2 File | Files] Path -> (sources-in Mode2 [File | Files] Path) where (element? Mode2 [tc+ tc-])
  Mode [File | Files] Path -> [[Mode | File] | (sources-in Mode Files Path)] where (relative? File)
  _ [File | _] Path -> (error "module: ~A has a source ~S, which is not a relative path" Path File))

(define relative?
  File -> (and (string? File) (not (= File "")) (not (= (pos File 0) "/")) (not (backslash? File))
               (not (and (> (shen-jit.bytes-length File) 1) (= (pos File 1) ":")))))

(define backslash?
  "" -> false
  (@s C S) -> (or (= C (n->string 92)) (backslash? S)))

(define field
  Key Fields Path -> (let Field (assoc Key Fields)
                       (if (cons? Field) (tl Field) (error "module: ~A has no ~A" Path Key))))

(define optional
  Key Fields -> (let Field (assoc Key Fields)
                  (if (cons? Field) (tl Field) [])))

(define sources-of
  Fields Path -> (let Dir (directory Path)
                   (map (/. S [(hd S) | (cn Dir (cn "/" (tl S)))]) (field sources Fields Path))))

\\ The directory of a path, or . for none.
(define directory
  Path -> (let Slash (last-slash Path 0 -1)
            (cond ((< Slash 0) ".")
                  ((= Slash 0) "/")
                  (true (shen-jit.bytes->string Path 0 Slash)))))

(define last-slash
  "" _ Last -> Last
  (@s C S) I Last -> (last-slash S (+ I 1) (if (or (= C "/") (= C (n->string 92))) I Last)))

\\ The sources, in order, sealed if Typed or a Library, and under (optimise +) if Typed, then the
\\ caller's typechecking, *hush*, optimise and sealing again, however it ends.
(define load-sources
  Name Sources Typed Library Budget
  -> (let Checking (if (tc?) + -)
          Quiet (value *hush*)
          Optimising (if (optimise?) + -)
          Sealing (sealing)
          Limit (maxinferences -1)
          Outer (trap-error (value *outer-limit*) (/. E []))
          Default (if (empty? Outer) Limit Outer)
          SourceLimit (if (cons? Budget) (hd Budget) Default)
          Inferences (inferences)
          Caller (value shen.*datatypes*)
          Seen (append (image-rules) (mapcan (fn public-rules) (required-by Name)))
          Loaded (loaded-list)
          _ (set *owned* (shen.assoc-> Name [] (owned-list)))
       (shen-jit.finally
         (freeze (do (set *outer-limit* Default)
                     (if Typed (optimise +) skip)
                     (if (or Typed Library) (shen-jit.seal +) skip)
                     (put Name public-rules [])
                     (map (/. Source
                            (do (maxinferences SourceLimit) (set shen.*infs* 0)
                                (set shen.*datatypes* (scope (append Seen (public-rules Name))))
                                (load-source Source)
                                (put Name public-rules (intersection (rules-of [Name])
                                                        (datatype-names (value shen.*datatypes*)))))) Sources)
                     (set *loaded* [Name | (loaded-list)])))
         (freeze (let Own (mapcan (fn public-rules) (difference (loaded-list) Loaded))
                      _ (set shen.*datatypes* (append Caller (scope (difference Own (datatype-names Caller)))))
                   (do (set *outer-limit* Outer) (maxinferences Limit) (set shen.*infs* Inferences)
                       (tc Checking) (set *hush* Quiet) (optimise Optimising)
                       (shen-jit.seal Sealing)))))))

\\ Definitions, including redefinitions, belong to the innermost loading module. include only
\\ changes scope, so the notification comes from rules->prolog, not remember-datatype.
(define note-datatype
  D -> (let Current (loading-list)
         (if (cons? Current)
             (set *owned* (shen.assoc-> (hd Current) (adjoin D (rules-of Current)) (owned-list)))
             skip)))

\\ A source sees the image, its dependencies' public rules and its own active rules.
\\ Only rules defined by this module can be published. An earlier image may have
\\ recorded ownership before modules recorded which of those rules were public.
(define public-rules
  Name -> (trap-error (get Name public-rules) (/. E (rules-of [Name]))))

(define scope
  Names -> (keep-named Names (value shen.*alldatatypes*)))

(define keep-named
  _ [] -> []
  Names [Entry | Entries] -> [Entry | (keep-named Names Entries)] where (element? (hd Entry) Names)
  Names [_ | Entries] -> (keep-named Names Entries))

(define datatype-names
  Entries -> (map (/. Entry (hd Entry)) Entries))

\\ The image's own: those it started with (main.c), but for those a loaded module defined.
(define image-rules
  -> (difference (datatype-names (trap-error (value shen-jit.*startup-datatypes*) (/. E (value shen.*datatypes*))))
                 (all-owned (owned-list))))

(define owned-list
  -> (trap-error (value *owned*) (/. E [])))

(define all-owned
  [] -> []
  [[_ | Names] | More] -> (append Names (all-owned More)))

(define rules-of
  Modules -> (all-owned (keep-named Modules (owned-list))))

\\ Every module Name requires, directly or not.
(define required-by
  Name -> (required-from (direct Name) []))

(define required-from
  [] Found -> Found
  [Module | More] Found -> (required-from More Found) where (element? Module Found)
  [Module | More] Found -> (required-from (append (direct Module) More) [Module | Found]))

(define direct
  Name -> (let Entry (assoc Name (requires-list))
            (if (cons? Entry) (tl Entry) [])))

\\ Scope the marker to a single definition. A top-level call to eval or load
\\ must never lend its filename to arbitrary code it runs.
(define with-origin
  File [define Name | _] F ->
    (let Outer (value *origin*)
      (shen-jit.finally (freeze (do (set *origin* [Name | File]) (thaw F)))
                        (freeze (set *origin* Outer))))
  _ _ F -> (thaw F))

(define quiet-load
  File -> (map (/. X (with-origin File X (freeze (eval X)))) (read-file File))
          where (value *track-sources*)
  File -> (shen.x.launcher.quiet-load File))

(define source-eval
  File X -> (with-origin File X (freeze (eval-kl (shen.shen->kl X)))))

(define load-forms
  File false Forms -> (shen.for-each (/. X (output "~S~%" (source-eval File X))) Forms)
                      where (value *track-sources*)
  File false Forms -> (shen.load-help false Forms)
  File true Forms -> (let Outer (value *checking-file*)
                       (shen-jit.finally
                         (freeze (do (set *checking-file* File) (shen.load-help true Forms)))
                         (freeze (set *checking-file* Outer)))))

\\ Type errors (docs/type-errors.md). As the checker checks a form that load or the REPL read, the
\\ kernel's type failure hook keeps what it tries as it checks a failed definition or expression
\\ again: the goals, then the failure, with the signatures and datatypes it had and where its source
\\ is, the file, else the REPL's input as [input Text]. Only the last failure is kept. Checks that
\\ pass never call the hook, and a hook set by the program is left alone. The hook is set for that
\\ check alone: what the form's evaluation or a library around the check (refine) checks would be
\\ checked a second time for nothing.
(define watched
  X A -> (if (= (value shen.*type-failure-hook*) false)
             (shen-jit.finally (freeze (do (set shen.*type-failure-hook* (fn record-failure))
                                           (shen.typecheck X A)))
                               (freeze (set shen.*type-failure-hook* false)))
             (shen.typecheck X A)))

(define record-failure
  [shen.goal X A Hyps K] -> (set *failure-goals* [[X A Hyps K] | (value *failure-goals*)])
  Event -> (do (set *type-failure* [Event (reverse (value *failure-goals*)) (value shen.*sigf*)
                                    (value shen.*datatypes*) (failure-source)])
               (set *failure-goals* [])))

(define failure-source
  -> (let File (value *checking-file*) Input (value *checking-input*)
       (cond ((not (= File "")) File)
             ((= Input "") "")
             (true [input Input]))))

\\ For each input the REPL reads, its text, which the kernel keeps in shen.*it*.
(define repl-input
  -> (set *checking-input* (value shen.*it*)))

\\ Whether an uncaught error is the failure kept last: the checker raised it, not running code, so
\\ its backtrace says nothing and is not shown (shen.toplevel-display-exception, main.c).
(define type-failure?
  Message -> (let Failure (value *type-failure*)
               (and (cons? Failure) (= Message (failure-message (hd Failure))))))

\\ Where an uncaught error from a check is, if it is the failure kept last, from lib/type-errors,
\\ loaded then; and whether it is. Nothing is printed when the library is missing or cannot place
\\ it. The message itself is the kernel's: a program that catches the error sees no difference.
(define report-failure
  Message Stream -> (let Typed (type-failure? Message)
                         Failure (value *type-failure*)
                         _ (set *type-failure* [])
                         _ (if (and Typed (not (= (nth 5 Failure) "")))
                               (trap-error (do (module.use [type-errors])
                                               (pr (type-errors.where Failure) Stream))
                                           (/. E shen.skip))
                               shen.skip)
                      Typed))

(define failure-message
  [shen.rule-failed F N] -> (make-string "type error in rule ~A of ~A~%" N F)
  _ -> (make-string "type error~%"))

\\ For main.c, after it reports an uncaught error from the launcher.
(define report-uncaught
  Message -> (report-failure Message (sterror)))

\\ A checked form evaluates outside its file's check: a check that its evaluation runs, as
\\ shen.work-through on forms read from a string, names no file, unless a load in it names its own,
\\ nor the REPL's input. That is put back when the evaluation returns, without a handler, which would
\\ raise the error again without its frames; after an error, the REPL reads the next input anyway.
(define evaluating
  X F -> (let File (value *checking-file*)
              Input (value *checking-input*)
         (cond ((and (= File "") (= Input "")) (thaw F))
               ((= File "") (let _ (set *checking-input* "")
                                 R (thaw F)
                                 _ (set *checking-input* Input)
                              R))
               (true (shen-jit.finally (freeze (do (set *checking-file* "")
                                          (if (value *track-sources*) (with-origin File X F) (thaw F))))
                               (freeze (set *checking-file* File)))))))

\\ Only a failure of the checker gets this context. A checked form may itself
\\ run a proof search at evaluation time, outside its definition's check.
(define check-error
  Form E -> (let Message (error-to-string E)
              (if (and (= Message "maximum inferences exceeded") (> (inferences) (maxinferences -1)))
                  (let File (value *checking-file*)
                    (error "~A~A~A (limit ~A)" Message (checking Form)
                           (if (= File "") "" (cn " in " File)) (maxinferences -1)))
                  (simple-error Message))))

(define checking
  [define Name | _] -> (cn " while checking " (str Name)) where (symbol? Name)
  _ -> " while checking a form")

\\ Module sources use the same evaluation as load, without its type reports or timing.
(define load-source
  [Mode | File] -> (let Checked (= Mode tc+)
                       _ (tc (if Checked + -))
                       Forms (without-home-directory (freeze (read-file File)))
                    (if Checked
                        (load-forms File true Forms)
                        (if (value *track-sources*)
                            (map (source-eval File) Forms)
                            (map (/. Form (eval-kl (shen.shen->kl Form))) Forms)))))

\\ -m on the command line: a descriptor's path, or a module's name.
(define command
  Argument -> (module.load Argument) where (shenmod? Argument)
  Argument -> (module.use [(intern Argument)]))

\\ shen-jit build FILE.shenmod [-o OUTPUT] [--open | --closed ...]: the module and what it requires
\\ loaded, sealed unless --open is given, then saved as an executable that runs the module's main, with
\\ --closed of what that can reach alone (docs/modules.md, closed.c).
\\ OUTPUT is the last part of the module's name by default, with .exe on Windows. Loading is quiet,
\\ and *hush*, sealing and the module path are as they were when it saves, so the program starts as
\\ the caller did, and finds modules where it runs.
\\ A typed program, (typed), loads under (optimise +), so that what typechecks, in every module it
\\ loads, compiles with its types (docs/modules.md), and is always sealed, as its code will rely on
\\ which definition each call reaches.
(define build-command
  Args -> (build-options Args none []))

\\ The options that were given, the last first.
(define build-options
  [] none _ -> (error "usage: shen-jit build FILE.shenmod [-o OUTPUT] [--open | --closed] ~A"
                      "[--keep FUNCTION] [--dispatch CALLER FUNCTION]")
  [] File Options -> (build File (check-options Options))
  ["-o" Output | Args] File Options -> (build-options Args File [[output Output] | Options])
  ["--open" | Args] File Options -> (build-options Args File [[open] | Options])
  ["--closed" | Args] File Options -> (build-options Args File [[closed] | Options])
  ["--keep" F | Args] File Options -> (build-options Args File [[keep (intern F)] | Options])
  ["--dispatch" F G | Args] File Options -> (build-options Args File [[dispatch (intern F) (intern G)] | Options])
  [Arg | Args] none Options -> (build-options Args Arg Options) where (shenmod? Arg)
  [Arg | _] _ _ -> (error "build: ~A is not an option, or lacks its argument" Arg))

(define check-options
  Options -> (error "build: --closed does not apply to --open")
      where (and (option? open Options) (option? closed Options))
  Options -> (error "build: --keep and --dispatch apply to --closed")
      where (and (not (option? closed Options)) (or (option? keep Options) (option? dispatch Options)))
  Options -> Options)

(define option?
  Name Options -> (cons? (assoc Name Options)))

\\ What every option Name was given.
(define option-values
  _ [] -> []
  Name [[Name | Values] | Options] -> [Values | (option-values Name Options)]
  Name [_ | Options] -> (option-values Name Options))

(define build
  File Options
  -> (let Fields (descriptor File)
          Main (main-of Fields File)
          Typed (cons? (assoc typed Fields))
          Seal (not (option? open Options))
          Output (if (option? output Options)
                     (hd (tl (assoc output Options)))
                     (default-output (hd (field name Fields File))))
          _ (if (and Typed (not Seal))
                (error "build: ~A is a typed program, which is always sealed, so --open does not apply" File)
                skip)
          Sealing (sealing)
          Optimising (if (optimise?) + -)
          Quiet (value *hush*)
          Preloaded (build-preloaded)
          Roots (trap-error (value *roots*) (/. E none))
          _ (shen-jit.finally (freeze (do (set *build-preloaded* (loaded-list))
                                          (set *hush* true)
                                          (shen-jit.seal (if Seal + -))
                                          (optimise (if Typed + -))
                                          (module.load File)
                                          (shen-jit.run-before-save)))
                              (freeze (do (set *build-preloaded* Preloaded)
                                          (set *roots* Roots)
                                          (set *hush* Quiet)
                                          (shen-jit.seal Sealing)
                                          (optimise Optimising))))
       (if (option? closed Options)
           \\ The reader can rebuild its two membership caches from the export lists.
           (do (shen-jit.element-initialise)
               (shen-jit.save-closed Output Main
                 [(map (/. X (hd X)) (option-values keep Options)) (option-values dispatch Options)]))
           (shen-jit.save-executable Output Main))))

(define main-of
  Fields File -> (let Main (assoc main Fields)
                   (if (cons? Main)
                       (hd (tl Main))
                       (error "build: ~A has no (main Function), the entry point it needs" File))))

(define default-output
  Name -> (let Base (last-part (str Name))
            (if (= (value *os*) "Windows") (cn Base ".exe") Base)))

(define last-part
  Name -> (let Slash (last-slash Name 0 -1)
            (if (< Slash 0) Name (suffix Name (+ Slash 1)))))

(define shenmod?
  Path -> (and (> (shen-jit.bytes-length Path) 8) (= (suffix Path (- (shen-jit.bytes-length Path) 8)) ".shenmod")))

(define suffix
  S N -> (shen-jit.bytes->string S N (- (shen-jit.bytes-length S) N)))

)
