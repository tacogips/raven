# Step 4: Rust and Veil check models, Java only on request

Status: implemented. Base commit `ff5530a`. The original Quint 0.35.0 implementation used Veil 2.0 (commit `57447722`), Lean 4.35.0 and elan 4.2.4.
Related: [raven-verify.md](raven-verify.md), [raven-init.md](raven-init.md).

2027-01-01. Raven pins [Quint 0.35.1](https://github.com/quint-co/quint/releases/tag/v0.35.1) with Rust evaluator v0.8.0. See [the Quint migration](raven-quint-once.md) for grouping and IR compatibility. The original 0.35.0 measurements below describe the earlier toolchain.

Goal: a project says what it expects of a model. What must hold is checked by Veil in every reachable state. What must be possible is searched with Quint's Rust simulator first.
TLC and Apalache stay available when they are named.

## 1. Decisions

| Question | Decision | Reason |
| --- | --- | --- |
| Default engine | Veil. An explicit `--backend` always wins | owner |
| Who chooses | one pure function over the arguments (section 2). It sees neither the model nor what is installed | same request, same engine on every machine |
| What the automatic path accepts | a closed list of options, and a closed list of forms in the model (section 3). Everything else is refused with its name | three reviews each found new forms that slipped past a list of known problems |
| Values that do not exist | Veil checks beside the invariant, in every state, that each partial operator has a value | exact, and nothing has to be proved on the text |
| How Raven adds that check | a small module that **imports the unmodified model** and adds one definition | the transitions and invariants checked are always the project's own text |
| A model that Raven or Quint cannot handle | no verdict, exit 3, with the command for TLC. Raven never starts a second engine by itself | a damaged installation would otherwise change the engine, and TLC needs Java and sees fewer undefined values (E9) |
| Veil is not installed | fail and name `raven veil install` | 5 GB, minutes of work, network, `git` and `npm` do not belong inside a check |
| Where Veil lives | a directory of Raven's own, never `~/.quint` | a direct `quint verify` in a mise environment with Lean 4.36.0 damages the workspace it uses |
| Installing, building, caching | Quint's own `quint veil install`, workspace and checker cache | Raven adds only what is missing: sections 5 and 6 |
| Expected violations | new command `raven quint refute SPEC NAME` | its exit codes separate "holds" from "no verdict" |
| What scripts read | one result line and one set of exit codes (section 4) | the output of an engine is not stable |

**What Quint 0.35.0 can translate.** This is the main limit of the plan. Of a random sample of 68 models of the neighbouring projects Quint translated 50 for Veil; the other 18 end in an error of Quint or Lean, also without Raven's module (E15).
Project B, which checks all its 44 models exhaustively, and the first user (7 models) lose none; a third project, which uses TLC for some of its 43 models, loses 18. Section 9 has the edit that removes one frequent cause.

## 2. Which engine runs

`choose(args)` in `formal/engine.odin`. First rule that applies:

| | Arguments of `raven quint verify` | Engine and path |
| --- | --- | --- |
| 1 | none, or only `help`, `--help` or `--version` | Quint, as before |
| 2 | `--backend X` or `--backend=X` before a `--` | X. All arguments go to Quint **as given**. X other than `veil`, `tlc`, `apalache`, no X, or the option twice: exit 2 |
| 3 | `--max-steps N`, otherwise only the options of rule 4 | Apalache, as before: all arguments go to Quint as given; an invariant is not required. N not a positive integer, no N, or the option twice: exit 2 |
| 4 | one SPEC, one or more names with `--invariant` or `--invariants`, and at most one each of `--main`, `--init`, `--step` | Veil, the **automatic path**: sections 3, 4 and 7 |
| 5 | anything else | exit 2: `raven: --temporal needs an explicit engine: add --backend veil, tlc or apalache` |

Rule 4 in detail. Options are written `--name value` or `--name=value`. `--invariant A,B` is split at commas; `--invariants` takes all words up to the next option, as in Quint. Each invariant, `--init` and `--step` is a name (`safe`, `lib::safe`), never an expression: the message says to define it in the model. `true` and `false` are not names; Quint drops `true` from the list without a word (E20). `refute` and `raven.json` use the same test of a name.
A name twice, no SPEC, two, a SPEC that does not end in `.qnt`, no invariant (`name what must hold: --invariant NAME`), words after `--` and every other option, also `--out`, are exit 2. The neighbouring projects whose scripts were read use nothing else with `quint verify` besides `--backend` and `--max-steps`; Raven itself also uses `--inductive-invariant`.

Each run prints one line on stderr, after the build links are prepared and before anything of the engine:

```text
raven: engine veil (default): checks every reachable state
raven: engine veil (default): checks every reachable state, and that get in do_delete, nth in step have a value
raven: engine apalache (--max-steps): only 8 steps, needs Java; not checked by Raven: that every operator has a value. Without --max-steps Veil checks every reachable state
raven: engine tlc (--backend): options go to Quint as given, needs Java; not checked by Raven: that every operator has a value
raven: engine veil (--backend): options go to Quint as given; not checked by Raven: that every operator has a value
```

Quint itself takes a missing value, `--max-steps x` and `--max-steps 0` without a word and starts Apalache (E21), so Raven checks both values itself.

With rules 2 and 3 Quint's streams and exit code pass through. TLC and Apalache get the managed `--server-endpoint` as today. Veil gets the installation and environment of section 5 and the lock of section 6.
A missing Java needs no code: Quint ends with exit 1 and says that there is no Java, for all three forms (E16), and the line above says who asked for it.

| Invocation (`raven quint verify S ...`) | Before | After |
| --- | --- | --- |
| `--invariant I`, `--invariants I J` | Apalache, 10 steps | Veil, every reachable state |
| the same, an operator without a value in some state | Apalache; not measured | no verdict, exit 3 |
| the same, a form that Raven or Quint cannot handle | Apalache, 10 steps | no verdict, exit 3, with the name of the form |
| the same, infinite state space | Apalache, 10 steps, ends | Veil runs until stopped, like TLC; section 9 has the ways out |
| the same, `Int.oneOf()` or another infinite set | Apalache | Quint names the set: exit 3 |
| `--invariant "n < 5"` | Apalache | exit 2: define it in the model |
| no invariant | Apalache, 10 steps | exit 2 |
| `--max-steps N` | Apalache, N steps | the same, named on stderr |
| `--inductive-invariant`, `--temporal`, `--tlc-config`, `--state-constraints`, `--observation`, `--proofs`, `--out`, any other option | Apalache, or refused by Quint | exit 2: name the engine |
| `--backend tlc`, `apalache`, with any options | as named | unchanged, one more line on stderr |
| `--backend veil`, with any options | the caller's environment and `~/.quint` | Raven's own installation, otherwise as given |
| no arguments, `help`, `--help`, `--version` | passed to Quint | unchanged |

For `--inductive-invariant` name Apalache: Veil gave no result for Raven's own `gapStable` within 400 s.

## 3. The check that every value exists

Quint's Lean library gives a default where Quint has no value, and treats a failing `assert` as a guard. All 17 forms tried were `ok` with Veil and an error in the simulator (E9). So the automatic path never runs a model alone.

**Steps.** (1) Raven copies SPEC and each transitive `from` import into the private run directory, preserving the relative paths. `quint compile S --target json [--main M] [--init I] [--step T] --invariant A,B --out F` uses that copy for S. It resolves every name. The `table` in F maps the id of a use to its definition. The compiled metadata preserves `A,B` as one string. Raven splits it and checks that the arguments of `q::inv` match the requested names. Standard output is discarded because Quint still prints the model there, up to 6.5 MB. A parse, type or name error in F gives exit 3 as described in section 7.
(2) Raven reads F with the closed list below and computes the conditions. The selected initial action must read no state variables. Both selected actions must assign every state variable in the main module and its imports. Raven checks the compiled read and update effects by variable ID and names the variable on refusal. Quint's effect checker already requires consistent assignments across action branches.
(3) Raven writes `raven_check.qnt` and runs Veil on it:

```quint
module raven_check {
  import own as raven_m0 from "./own"
  import lib as raven_m1
  action raven_init = raven_m0::init
  action raven_step = raven_m0::step
  def raven_4_ok_at(raven_2_l: List[int], raven_3_i: int): bool = and(ilte(0, raven_3_i), ilt(raven_3_i, length(raven_2_l)))
  val raven_5_ok_step: bool = implies(ilt(raven_m0::n, 3), raven_4_ok_at(raven_m0::hidden, 0))
  val raven_defined = eq(raven_5_ok_step, true)
  val raven_inv1 = eq(implies(true, raven_m0::safe), true)
}
```

`quint verify FILE --backend veil --main raven_check --init raven_init --step raven_step --invariants raven_inv1 ... raven_defined --out OUT`

- The wrapper imports the captured SPEC beside it. Compile and verify therefore use the same file contents even if a source or import is saved between the two commands. The relative import keeps the wrapper text stable across worktrees. Relative imports can leave the current project. Raven refuses an absolute import or a path that would escape the snapshot.
- One `from` is enough: Quint then also finds the modules that the file imports (E10).
- Names of the source are always written with their module and every name that Raven makes is numbered, so neither can hide the other, and no name is reserved except the module `raven_check`.
- `eq(..., true)`: without it Lean could not decide the condition for 2 of 9 random models (E14).
- Quint names the violated invariant and the states carry the variables of the model (E10).
- Quint strings have no escape syntax. The wrapper and displayed trace preserve the literal's bytes. Raven refuses a string containing a double quote or line break if it cannot render that value as a Quint literal.

| Violated | Result |
| --- | --- |
| `raven_defined` alone | no verdict, exit 3. Raven prints the states and the uses that have a condition, for example `get in do_delete` |
| `raven_invN` | the N-th invariant is violated. Its guard checks initial definedness and the invariant's own definedness |

Veil judges a state before it computes its successors. An undefined step prevents checking successors of that state. An invariant that already fails with a defined value in that state still gives a counterexample. An `init` without a state can give `ok` with 0 states. Raven reports no verdict in that case (section 7, E8).

**The closed list.** Raven reads the compiled model with these shapes. A kind of node or declaration, a field, an operator, a number of arguments or a position that is not listed is refused:
`raven: no verdict: operator zork in do_delete is not known to Raven; rewrite it, or name an engine with --backend`. There is no default case that lets a node pass. An operator can only be judged where it is reached from `init`, `step` or an invariant; declarations are judged in all modules.

| Kind | Accepted |
| --- | --- |
| Declarations | `def`, `var`, `typedef`, `import`, `export`. So `const`, `instance` and `assume` are refused, with or without overrides |
| Definitions reached | by `qualifier`: `val`, `def`, `pureval`, `puredef`, `action`, `invariant`. So `temporal`, `run` and `observation` are refused where they are reached, and may stand in the file otherwise. In an expression: the same without `invariant`, and `nondet x = S.oneOf()` |
| Nodes | `int`, `bool`, `str`, `name`, `app`, `lambda`, `let` |
| Fields | those of the next table |
| Names | a variable, a definition, a parameter, `Int`, `Nat`, `Bool` |
| Total operators | `eq neq iff not ilt ilte igt igte iadd isub imul iuminus`, `Set Map List Tup Rec`, `contains in union intersect exclude subseteq size powerset flatten to tuples`, `keys put setOfMaps`, `field with item variant`, `append concat length indices range allListsUpTo` |
| Operators as arguments | a lambda, the name of a definition with parameters, or an operator parameter; only for the operators in "Position" below and for operator parameters of definitions |

| Object | Fields besides `id` and `kind`; those in brackets may be missing |
| --- | --- |
| the whole | `stage`, `main`, `modules`, `table`, `types`, `effects`, `errors`, `warnings`, `invariants`; no `id`, no `kind` |
| a module | `name`, `declarations`, [`doc`]; no `kind` |
| `def` | `name`, `qualifier`, `expr`, [`typeAnnotation`], [`doc`] |
| `var` | `name`, `typeAnnotation`, `depth`, [`doc`] |
| `typedef` | `name`, `depth`, [`type`], [`params`], [`doc`] |
| `import`, `export` | `protoName`, [`defName`], [`qualifiedName`], [`doc`]; `import` also [`fromSource`] |
| `int`, `bool`, `str`; `name`; `app` | `value`; `name`; `opcode`, `args` |
| `lambda`; one of its `params` | `params`, `qualifier`, `expr`; `name`, [`typeAnnotation`] and no `kind` |
| `let`; its `opdef` | `opdef`, `expr`; `name`, `qualifier`, `expr`, [`typeAnnotation`] |

`doc` is the text of a `///` comment. Quint writes it for a module and for a declaration, never for an expression (E20). Raven ignores it. Inside `table`, `types` and `effects` only what Raven looks up is read: the `id` of a definition, and a type.

So these are refused: a built-in given by name (`s.map(head)`, which Veil and the simulator reject as well), an alias of an operator (`pure def g = f`), a `let` that yields an operator (`s.map({ val k = n x => x / k })`), a local operator with an operator parameter, `chooseSome`, `getOnlyElement`, `isFinite`, all temporal and `run` operators.
None of them is reached in the 710 models that section 3 accepts. `tests/` compares each total operator, with its edge cases, between Veil and the simulator (E11); an operator joins the list only with such a comparison.

| Partial use | Condition |
| --- | --- |
| `m.get(k)`, `m.set(k, v)`, `m.setBy(k, f)` | `k` in `m.keys()`; for `setBy` also the condition of `f` at `m.get(k)` |
| `S.setToMap()` | `S.map(p => p._1).size() == S.size()`. Veil and Rust/TLC choose different values when distinct pairs share a key |
| `l[i]`, `l.replaceAt(i, x)` | `0 <= i` and `i < l.length()`; the first is left out for a non-negative literal |
| `l.head()`, `l.tail()` | `0 < l.length()` |
| `l.slice(i, j)` | `0 <= i`, `i <= j`, `j <= l.length()` |
| `a / b`, `a % b` | `b != 0`; none for a literal other than 0 |
| `a ^ b` | `0 < b`, or `b == 0` and `a != 0`; none for a positive literal `b` |
| `assert(p)` | `p` |

| Position | Condition of the whole |
| --- | --- |
| any operator of the list | those of all arguments together |
| `and`, `all` | in order, a later element matters where the earlier predicates are true. A nested `all` or `any` consisting of predicates can serve as a guard. An assignment, a nondeterministic binding, or a named or compound action with writes contributes its own definedness condition. If an obligation remains unproved, Raven names the opaque action elements and suggests moving their guards to the enclosing `all` |
| `or`, `implies`, `if` | in order: a part matters only where it is reached |
| `any` | all alternatives |
| `x' = e` | that of `e` |
| `nondet x = S.oneOf() A` | that of `S`, and that of `A` for all `x` in `S` |
| `forall`, `exists`, `filter`, `map`, `mapBy`, `select` | that of the collection, and that of the body for all its elements. Stricter than an `exists` that stops at the first hit |
| `fold`, `foldl`, `foldr` | the same fold over a pair (still defined, accumulator) |
| `match` | per case; a case has one parameter or none |
| `val x = e`, `def f(p) = e` in an expression | that of `e` where `x` or `f` is used, not where it is written |
| call of a definition | those of the arguments, and the condition of the definition at these arguments |

In the compiled model these have other names: `all` is `actionAll`, `any` is `actionAny`, `x' = e` is `assign`, `if` is `ite`, `match` is `matchVariant`; in the table before, `l[i]` is `nth`, `/ % ^` are `idiv imod ipow`.

**How the text stays small.** A definition whose parameters are all values gets one condition definition (`raven_4_ok_at`), with the types of the source, else those that Quint inferred. If one of them cannot be written, all are left out; if Lean then fails, that is no verdict. A definition with an operator parameter is expanded at each call.
Expanding everything gave texts of up to 42 MB; like this 72 KB is the largest and 0.3 KB the median (E12).

No proof on the text is attempted: apart from literals every condition is checked by Veil. The cost is small: the first check of `bounded_layout` took 26 s against 23 s without the condition, with the same states.

**How many models.** All distinct `.qnt` files outside `vendor` in this repository's siblings, read only: 738. 24 have no `init` and `step`, one did not compile in 60 s, 713 compiled.

| | Models |
| --- | --- |
| accepted by the closed list | 710: 384 without a condition, 326 with one |
| refused by the closed list | 3, each with a constant without a value, which Quint cannot run either |
| Raven's module accepted by Quint's type check, of the 326 | 326 |
| translated for Veil by Quint, random sample of the 710 | 50 of 68, so about three quarters |
| the 18 others | 6 recursion limit of Lean, 4 assignments that read each other through a definition, 3 a record field named `mk`, 5 other errors of Lean, one of them slowness beyond 75 s |

The earlier count of 8 models that need TLC looked only at the text and was wrong. The translation sample predates the workspace recursion setting. See the large model measurements below for the scope of that change.

Not covered: `fold` over a set is checked only for the order that the engine takes, as with TLC.

## 4. Commands

### `raven veil install [--check]`

Installs Veil for the Quint in use, ahead of time. It first prints:

```text
raven: installing Veil for Quint 0.35.1 in DIR
raven: downloads elan 4.2.4, Lean 4.35.0 (about 0.6 GB), Veil and Lake dependencies, npm packages, solvers and Quint's Rust evaluator
raven: needs about 5 GB of disk, git, curl and npm; takes from several minutes to most of an hour
```

`--check` changes nothing and downloads nothing. It prints `ready DIR` or `not installed DIR`, then `installation N GB, C checkers N GB, limit N GB`, all on stdout. When the directory is unusable, stderr reports the reason and the install command for the `tool veil` log (section 8).
Exit 0 means ready, including an already-ready installation. Exit 1 means setup failed or `--check` found the installation unready. Exit 2 means a usage or settings error. Readiness checks share the lock with verification. A repair or cleanup takes the lock exclusively, and commands print a message when they have to wait for the lock.

Run `raven veil install` once on older installations to apply the large-model build setting. The installer reuses the pinned downloads and dependency checkout. `--check` compares the installed `lakefile.lean` option and the `.raven-ready` stamp with Raven's current build setting and reports an outdated installation if either differs. The installer applies the setting under the installation lock, clears the checker and proof caches, runs both warm verdict checks, and writes the stamp. Subsequent checks build their checkers on demand. Quint's checker key hashes the library digest, compiled spec and generated Lean source. The Lake option is outside that key, so Raven invalidates the caches during the upgrade.

#### Large model checker builds

Quint 0.35.0 invokes `lake lean` on a generated file that imports `Quint` and loads the compiled model with `quint_module`. On two models of about 460 lines, Lean reported its recursion error at that command during elaboration. Lean 4.35.0 defaults to a depth of 512. Increasing the Lean thread stack to 32 MiB with `--tstack=32768` still produced the error. Lean emitted a binary and exited with an error, so Quint discarded the build. `-DmaxRecDepth=4096` let one model elaborate and enter exploration with the default thread stack. The other still failed at the same command with a command-line depth of 16,384. Veil also sets a depth of 1,024 inside its module scope. Source line count omits the structure and nesting that determine elaboration depth.

Raven sets `-DmaxRecDepth=4096` using the root package's `moreLeanArgs` in its private Lake workspace. `lake lean` reads it for generated files outside the package's libraries. Quint supplies no user flag for this setting. The option changes how much recursion Lean permits while it translates the model. State generation, reachable states, invariant selection and the rules for accepting a verdict are independent of this setting. An exhausted build still returns exit 3. Break up deeply nested expressions, split large actions or invariants, or use explicit TLC for finite models whose semantics agree with TLC's. [Lake configuration](https://lean-lang.org/doc/reference/latest/Build-Tools-and-Distribution/Lake/)

On the unbounded model that compiled, the native checker grew to about 343 MiB RSS after six seconds of exploration, when the test stopped it. A separate three-second run of the checker reported over 1.3 million distinct states on its own progress stream. The automatic Raven command showed the engine selection during exploration. When the test killed only the checker, Raven reported the signal and returned exit 3.

Measured on Darwin arm64 with Quint 0.35.0 and Lean 4.35.0. The dependencies were already built, and each model needed a fresh native checker. Build time covers the `lake lean` subprocess, including elaboration, C emission and native linking. Peak RSS is the per-process maximum reported by `getrusage` for the build and its children. Each model has four reachable states. The 1,000-line model groups its predicates into three definitions, so its longest conjunction is shorter than the one in the 460-line model.

| Synthetic Quint source lines | Checker build wall time | Peak build RSS | Veil distinct states |
| ---: | ---: | ---: | ---: |
| 200 | 19.1 s | 1,096 MiB | 4 |
| 460 | 41.3 s | 1,122 MiB | 4 |
| 1,000 | 38.8 s | 1,052 MiB | 4 |

On the 460-line fixture, Veil and `--backend tlc` both accepted `safe` and
rejected the mutant. Both counted four distinct states for the successful
check. TLC counted four distinct states on the mutant, and Veil returned
the four-state trace `0, 1, 2, 3`. That trace contains the entire reachable
state space of this deterministic fixture.

### `raven veil clean [--all]`

Deletes all compiled checkers and the proof modules of `--proofs` (`Quint/Cache` in the workspace and below `.lake/build`) and the leftovers of killed runs (section 6) whatever their age, with `--all` the installation too. It waits for running verifications and names what it removed. Exit 0, 1 on failure, 2 usage.
`raven veil clean` clears damaged cache slots, including checker names occupied by files or symlinks. It removes the cache entries themselves and leaves symlink targets alone. `raven veil clean --all` and `install` replace the full installation.
If cleanup cannot inspect a cache directory, it reports the path and OS error and exits 1. Automatic cache maintenance warns about inspection failures and preserves the verification verdict.

### `raven quint verify`

The automatic path ends with one of these; the last line on stdout is the result:

| Exit | Line | Meaning |
| --- | --- | --- |
| 0 | `holds safe, inv2: veil, 4938 states` | true in every reachable state |
| 1 | `violated safe: veil, 7 states` | the states come before it, one `[State N]` line and one line per variable |
| 2 | | usage |
| 3 | none; `raven: no verdict: REASON` on stderr | output setup failure, parse or type error, a refused form, a model that Quint does not translate, a failed build, missing Quint or Veil, an undefined value, no initial state, unreadable output, a signal |

Nothing else goes to stdout. When Quint cannot translate the model, Raven prints Quint's message (section 7) and `raven: --backend tlc also visits every reachable state (needs Java)`. When the message contains `read each other through a definition`, it adds the edit of section 9. Raven reports source diagnostics from both verification and refutation with the original file paths. These texts are advice; no verdict depends on them.
Before, exit 1 stood for a violation and for every error. A script that tests for 0 is not affected.

### `raven quint refute SPEC NAME`

Succeeds when the invariant NAME is violated. It replaces `if ! raven quint verify ...`, which also "passes" on a typing error. NAME must name an invariant. Use `--main M`, `--init A` and `--step A` to select the module and actions.
On Darwin and Linux, both automatic verification and refutation validate Veil settings before preparing the output directories or invoking Quint. Invalid settings give exit 2.

`--seed N`, `--sim-samples N` and `--sim-steps N` set the Rust simulator's seed, sample limit and step limit. The defaults are 42, 20,000 and 60. Enter plain decimal integers without leading zeroes. The seed accepts 0 through 18,446,744,073,709,551,615. Both limits accept 1 through 9,007,199,254,740,991. Invalid values and duplicate options exit 2. `--max-steps` is reserved for bounded `verify`.

1. Raven invokes Quint 0.35.1 with `quint run --backend rust` and four threads and prints the effective settings on stderr. On Darwin and Linux it runs the source snapshot. It uses the installed Rust evaluator under the shared lock when the Veil installation has its readiness marker. Without the installation Quint uses the caller's `QUINT_HOME` or `~/.quint` and can download the evaluator.
2. On a violation with a trace, Raven compiles the selected invariant and confirms that NAME resolves to a value definition. An action, a state variable, an error or a missing trace gives no verdict. A valid trace is printed from FILE.
3. On a simulator miss, Raven reports how many samples were searched and invokes the automatic path of `verify` to check every reachable state.

| Exit | Meaning | Line on stdout |
| --- | --- | --- |
| 0 | NAME is violated | `violated NAME: simulator, 7 states, seed 42` or `violated NAME: veil, 7 states` |
| 1 | NAME holds in every reachable state: the expected violation is missing | `holds NAME: veil, 212 states` |
| 2 | usage | |
| 3 | no verdict, as for `verify` | the reason on stderr |

It works for a model that Veil cannot take as long as the simulator finds the violation; it found all 23 expected violations of this repository.
An order-dependent `fold` on a set can give different outcomes in Veil and Rust. The automatic verification engine line identifies set folds and the verdict applies to Veil's iteration order. A simulator witness applies to Rust's order. Ordered list folds preserve their specified order.

## 5. Installation

```text
ROOT/                                    default ~/.cache/raven/veil
  quint-0.35.1-darwin-arm64.lock         flock, never deleted
  quint-0.35.1-darwin-arm64/             QUINT_HOME of every Veil run
    .raven-ready                         written last
    tools/  tmp/                         tool links and installation scratch files
    user-home/                           private git and npm home
    rust-evaluator-v0.8.0/
    veil/elan/  veil/workspace-HASH/     made by Quint
      .lake/quint_checkers/KEY/          checker, variables.json
```

- ROOT: `RAVEN_VEIL_HOME`, else `home` in the table `[veil]` of `~/.config/raven/config.toml` (`XDG_CONFIG_HOME` respected, `~/` allowed), else the default. It must be absolute and **may hold only letters, digits, `/ . _ - + @ ,` and bytes above 127**:
  Quint unpacks its evaluator with `tar -xzf PATH -C DIR` through a shell, unquoted, and `:` would split `PATH`. Anything else is exit 2 before a child starts; the message says to make a link with a plain name and to name the link, which works (E1). Raven does not resolve links. All projects and worktrees share ROOT.
- An existing configuration path must resolve to a readable regular file when Raven needs it to resolve a setting. Otherwise the command exits 2 and names the file.
- Quint keys the workspace by its dependencies only: another Quint with the same Veil would replace the library below running checks, so the version is in the name. The platform is there for a shared volume.
- Only Quint 0.35.1 is accepted for Veil (`VEIL_QUINT_VERSION`): sections 3 and 6 rely on its files. Another version: exit 3, with `--backend tlc` as the alternative. Windows: Quint refuses Veil there; Raven says so before doing anything.

**Steps of `install`.** (1) If the lock file exists, take its shared lock and check readiness. Print `ready` and exit 0 if the marker and the tools pass the checks. (2) When the installation needs repair or the lock is absent, release any shared lock and take the lock exclusively. Recheck readiness in case another installer completed setup while this invocation waited. If a lock is busy, print `raven: waiting for another raven veil command`, then block.
(3) Remove Quint's `veil/.setup.lock` under the exclusive Raven lock. A child installation started by Raven inherits that lock, so a leftover PID can be discarded.
(4) Make `tools/` and `tmp/` anew; the warm model lies in `tmp/`, the working directory of all children, removed at the end. `install` works in any directory, does not call `build_paths` and never creates `.raven`. (5) `quint veil install`, output passed through.
(6) `quint run` on the warm model, which fetches the Rust evaluator; `quint veil install` does not (E5). (7) Two real checks of the warm model with `--out`: `safe` must give `ok`, `small` must give `violation` with `violated` equal to `["small"]`. (8) Write `.raven-ready`.

Readiness requires `.raven-ready`, the installed elan, working git and pinned Lean and Lake binaries, and a built workspace with its packages. `quint veil status` must also succeed in the isolated environment. `install --check` and verification check this under the shared lock. A missing lock file means the installation is absent.
An interrupted installation has no marker; the next `install` continues where Lake stopped. `clean --all` deletes `.raven-ready` and the workspace's `.quint-built` first, so an interrupted removal is never ready, then everything else, and `tools/` last. It removes only a directory with the exact name below ROOT that holds `.raven-ready` or `tools/`, or is empty; so a second `clean --all` finishes an interrupted one.

**Isolation.** Quint prefers an `elan` on `PATH` and hands its whole environment to Lake; Veil also obeys `LAKE`. So the child gets a new environment, not an edited one:

| Variable | Value |
| --- | --- |
| `PATH` | `tools:veil/elan/bin:/usr/bin:/bin:/usr/sbin:/sbin`. For bootstrap: `tools/` and the system directories, or `tools/` alone, below |
| `QUINT_HOME`, `ELAN_HOME` | the directory above, and `veil/elan` in it |
| `TMPDIR` | the **absolute** path of a private directory, removed afterwards: `.raven/veil.RANDOM` of the project for a run, `tmp/` for `install`. A relative one fails at every build, since `lake` runs in the workspace; white space in it does no harm (E17) |
| `HOME`, `GIT_CONFIG_NOSYSTEM` | `user-home/` in the installation and `1`. Git and npm use the private home for configuration and cache files |
| `USER`, `LOGNAME`, `LANG`, `LC_ALL`, `TERM`, `NO_COLOR`, `FORCE_COLOR`, `SSL_CERT_FILE`, `SSL_CERT_DIR`, `http_proxy`, `https_proxy`, `no_proxy` (both cases) | the caller's, when set |
| `ALL_PROXY`, `all_proxy`, `CURL_CA_BUNDLE`, `GIT_SSL_CAINFO`, `GIT_SSL_CAPATH`, `NODE_EXTRA_CA_CERTS`, `npm_config_registry`, `NPM_CONFIG_REGISTRY` | the caller's, for the installer only |

`tools/` links `git`, `curl`, `node` and on Linux `unzip`. For `npm` and `npx` it holds a small script that starts them at their own path, because the script that mise installs as `npm` looks for `node` next to the path it was started by. Raven calls `mise which NAME` through the resolved shim target and continues through `PATH` if that lookup fails. The same lookup applies to `quint`. When no candidate works, Raven names any inactive shim, the project directory, and the corresponding `RAVEN_TOOL_NAME` override. If mise reported an error, Raven includes its first line so an untrusted configuration can be distinguished from a missing tool version. `raven veil install` also works outside a project: if no Quint is active there and `RAVEN_TOOL_QUINT` is unset, it asks `mise where github:quint-co/quint@0.35.1` and uses that copy, without downloading one. Checks never do this. Raven checks each executable in the install environment before downloading. The environment table is exhaustive. Variables such as `SSH_AUTH_SOCK` and npm's user-config override stay in the caller.
Nothing is written to `~/.quint`, `~/.elan` or a mise directory, and `use_mise_lean` is not called on this path.

An `elan` in a system directory, as some Linux distributions install it: in a run Raven's own comes first. For `install`, when a system directory holds `elan`, `lake` or `lean`, `tools/` also gets a link to every other program of the four directories and is the whole `PATH`; Quint then finds no elan and installs its own (E18).

## 6. Checker cache

Quint caches the compiled checker under a digest of the Quint library, the compiled model and the kind of check. Its key ignores ordinary comments, layout and the path of the file. A doc comment (`///`), any change to a definition and another list of invariants give a new checker. Raven adds no second key and no cache of verdicts.

The installation and its compiled checkers are part of the trusted toolchain. Quint 0.35.0 trusts the checker stored for its key and maps `no_violation_found` to `ok` without exposing the checker's exit status or termination reason in `--out`. Replacing a cached executable can therefore forge a verdict. Keep the cache on storage writable only by trusted users. A runtime integrity check or stronger result contract requires a change to how Quint invokes the checker or exposes its result.

The gap is the size: Quint keeps the **four** checkers used last, about 100 MB each, and has no option for it. It sorts by the time of the checker directory and deletes all beyond four that were not used within 60 s. So Raven dates them ahead:

- *Hold*, before a Veil run, every 20 s while it runs, and after it: Raven shifts checker dates forward by 10 years. It clamps dates to the preceding four years before shifting and measures a future logical use time as now. Only names of 16 hexadecimal digits count here, for the limit and in `install --check`. Quint builds `installing-XXXXXX` beside them. An entry that vanishes is passed over.
  The repetition protects the checker in use: Quint dates it to the present when a check starts, so after 60 s it would be the first one that a concurrent build deletes (E3). Raven waits for the child with a time limit of 20 s in a loop; no thread.
- *Limit*, after a run: `RAVEN_VEIL_CACHE_GB` takes precedence over `cache-gb` in `[veil]`. The setting is a positive integer and defaults to 5 (about 50 checkers). The least recently used go first, never one used in the last 10 minutes.
  Raven renames an entry to `.lake/raven-trash.KEY` before removing it. If the volume cannot accept the rename, it removes the executable first and then removes the rest in place.
- In the same step leftovers of killed runs older than one hour are deleted: `QuintVerify_*.lean`, `.lake/model_checker_builds/QuintVerify_*`, `.lake/quint_checkers/installing-*`, `.lake/model_checkers/.QuintVerify_*.tmp`, `.lake/raven-trash.*`. Veil never deletes the `.tmp` files itself; two of them held 139 MB after these experiments (E21).
- A subsequent run also reclaims abandoned `.raven/veil.RANDOM` directories older than one hour. Active runs hold their own lease, which child processes inherit. The source snapshot is removed with the run directory.

**Locking.** A Veil run and the ready path of `install` hold the lock file shared. Installation or repair and `clean` hold it exclusively. The limit and the leftovers are handled only if the exclusive lock is free at once; otherwise a later run does it. `Quint/Cache` is not limited, since Raven never uses `--proofs` itself.
`clean` checks under the exclusive lock whenever the lock file exists, including while the first `install` is checking the Quint version before creating the installation directory. With neither an installation directory nor a lock file, `clean` creates nothing.
The Quint child inherits the lock, so a killed Raven cannot expose an in-progress installation or check to cleanup. The lock ends when the last process using it exits. The rest is Quint's and Veil's: a checker is put in place by a rename, equal checks at once keep the first one, and one lock per workspace lets one C build run at a time.

| Event | Result |
| --- | --- |
| Verification killed while compiling | no checker is installed; the next run compiles again and is right (E4) |
| Cache or one checker deleted | compiled again |
| `checker` empty or missing from a cache entry, `variables.json` damaged | no verdict, exit 3 (E2) |
| A long check while another one prunes | its checker is held every 20 s and stays. If Raven was killed and Quint goes on: the check ends, at worst it is compiled again later |
| Several checks of the same model at once | each compiles, all agree (E6) |

**What the first run costs.**

| Request | Result |
| --- | --- |
| One checker for several properties | `--invariants a b c` compiles once if all hold. A violation ends at the first one. So put what must hold into one call and use `refute` for the rest |
| `--search-observations` for witnesses | not used: Quint compiles again after each observation it reaches. Three took 87 s against 27 s for the invariants alone; the simulator needs about 1 s each |
| Key without irrelevant changes | done by Quint, except doc comments and unused definitions |
| Compilations in parallel | `raven verify --jobs` (default at most 4). Four at once took 49 s, one 20 s: about 1.7 times faster than in sequence, because Veil serialises the C part |

Quint 0.35.0 does not allow a checker that takes the property at run time, more than one C build at a time per workspace, or another number of kept checkers. Small models therefore stay slower than with TLC at the first check: 7 to 38 s here, 3 to 12 s with TLC. Repeated checks take under 1 s for a small model and 8 s for `bounded_layout`, mostly `quint compile`.

## 7. Verdicts

- Raven reads the file of `--out`, never the text of an engine. `formal/verdict.odin`, pure: exit code, bytes of the file, names asked for, engine.
- From Veil. `violated` requires exit 1, `status` equal to `violation`, a non-empty `trace`, and at least one requested name in `violated`, with no duplicates. `holds` requires exit 0, `status` equal to `ok`, and `exploredStates` of at least 1. A report naming only `raven_defined` gives no verdict.
- From the simulator: `violation` with exit 1 and a non-empty `trace`, or `ok` with exit 0. One invariant is asked for, so the name is known.
- Everything else is no verdict: `failure`, `error`, no `status` (parse, type, unknown name), an unknown `status`, no file, a file that is not JSON, two facts that contradict each other, a signal.
- **Messages.** With `--out` Quint prints neither errors nor states (E21). So every child of the automatic path and of `refute` runs with standard output to the null device and standard error inherited, and Raven prints from the file, on stderr: for each entry of `errors` one line `SOURCE:LINE:COLUMN: EXPLANATION` with the first of `locs`, counted from 1, or the explanation alone without one; then `raven: no verdict: ` and `message`, in full.
  Compile and simulator diagnostics refer to the original source paths, including imported files.
  `errors` is often empty and `message` holds everything (unknown `--main`, missing SPEC, every failure of Veil). Without a file, or with neither in it: `raven: no verdict: quint compile ended with exit 1 and no message`.
- Each start of Quint gets a new `--out` in the private directory. The automatic path takes no `--out` of the caller, so an old file can never be read.
- Runs with `--backend` or `--max-steps` are not read at all: their exit code is Quint's.
- A time limit is the caller's. A killed run ends with 128 plus the signal when Raven itself is killed, with 3 when only the checker is.

## 8. `raven verify`, `raven init` and `raven.json`

Starter steps: step 2 becomes `cmd_quint({"verify", "specs/counter.qnt", "--invariant", "safe"})`. Without Veil it fails with the install command.

`raven.json`, still version 1, says what is expected:

```json
{"version": 1, "models": {
  "odin/s3/upload.qnt": {"invariant": "inv_all", "verify": ["inv_all", "inv_order"], "refute": ["neverRetried", "neverDone"]},
  "odin/ui/grid.qnt": {"verify": ["safe"],
    "engine": {"name": "apalache", "max_steps": 8, "reason": "the grid has no bound; reviewed 2026-12"}}}}
```

- `verify`: names of invariants that must hold in every reachable state. One part `check` with all of them, so one checker: `R quint verify M --main X --init I --step S --invariants A B`.
- `refute`: names of invariants that must be violated. One part `refute` per name: `R quint refute M NAME --main X --init I --step S`. An explicit model `seed` is passed to both simulation and refutation. Without a configured seed, simulation uses 12345 and refutation uses 42.
- `invariant` selects the simulation property. Otherwise Raven uses a local `safe` unless it is listed in `refute`, then the first name in `verify` if available. With neither candidate Raven skips the simulation. An empty list, a duplicate name, a name in both lists, and an invalid name are configuration errors with exit 2.
- `verify` held arguments of `quint verify` before. An entry that starts with `-` is now an error that names the new form. None of the projects read here has a `raven.json` yet.
- `engine`, optional: `name` (`veil`, `tlc`, `apalache`) and a non-empty `reason`. `max_steps`, a positive integer, is required with `apalache` and refused otherwise. The `check` then runs with `--backend NAME`, for `apalache` also `--max-steps N`, after the arguments above; so by rule 2, and it passes only with exit 0. `engine` in an entry without `verify` is an error of the file, exit 2, since it would do nothing. `veil` is for a form that Raven refuses and Quint accepts. `engine` does not change `refute`.
- Whether a name exists is Quint's business in an entry with `verify` or `refute`, since it may be imported (section 9), and Raven's scanner does not follow imports. For such an entry `model_parts` in `formal/discover.odin` reports neither "no action", "no value" nor "has init and step but no invariant" and makes the parts; a wrong name makes the part fail with Quint's message. The model part simulates whenever it has a selected invariant (the configured `invariant`, a local `safe`, or `verify[0]`), regardless of whether the scanner sees those actions or that invariant. `main` must still be a module of the file. All other models keep today's rules.
- `formal/scan.odin` learns the keyword `invariant` of Quint 0.35.0: `invariant safe = ...` counts as a value, as section 3 accepts it.
- The engine follows from `raven.json` alone, so `raven verify --list` still starts only `git`, compiles nothing and writes nothing:

  ```text
  check        odin/s3/upload.qnt (inv_all, inv_order: veil)
  check        odin/ui/grid.qnt (safe: apalache, 8 steps, needs Java: the grid has no bound; reviewed 2026-12)
  refute       odin/s3/upload.qnt (neverRetried: simulator, then veil)
  raven verify: 3 parts, 0 skipped, 0 unresolved; 1 needs Java
  ```

  The last part of the summary line is left out at 0.
- Tool parts: `tool veil` (`R veil install --check`) if a `check` uses Veil. Its failure blocks those checks and its log names the install command. `tool tlc` and `tool apalache` warm their own requested Java backends. A failure blocks checks for that backend. A `refute` needs `tool quint` and requests Veil itself when the simulator finds nothing.

`raven init` and `raven init --verify` write no engine and no Java anywhere, and their output stays byte-equal. The starter template lives in another repository; the list for it: remove `java`, add `raven veil install` to the setup text.

## 9. Moving a project

This is the guide for the README, in this order.

1. Install: `raven veil install`, once per machine.
2. What must hold: drop `--backend` and `--max-steps` from the call and drop a launcher of your own around `quint verify`: `raven quint verify MODEL --invariant I`. What must be possible: `raven quint refute MODEL NAME`. Read the exit code, not the text.
3. It ends: done. The check now covers every state instead of the first N steps, without Java.
4. It says an operator has no value: the model is wrong there, or the property is. Guard the use, or `put` instead of `set`.
5. It says that assignments read each other through a definition: read the old values first. With `val na = f(b)` and `val nb = g(a)`, `all { a' = na, b' = nb }` is refused and `{ val x = na val y = nb all { a' = x, b' = y } }` is accepted (E19). A record field named `mk`: rename it.
6. If Lean's build limits are exhausted, split deep expressions or large actions and invariants. For other translation failures, use `--backend tlc` or an `engine` entry with that reason in `raven.json` where TLC's semantics fit. TLC needs Java. It can miss a missing key in `set` or `setBy`, out-of-range `replaceAt`, reversed `slice` bounds and a failed `assert`. TLC floors division and uses floor-based remainder with negative dividends. TLC's remainder operator rejects a negative divisor. Veil and the simulator truncate toward zero. TLC can also evaluate a partial expression after an earlier disjunct in an action guard has already succeeded.
7. If the check has entered exploration and the model has an unbounded reachable counter, list or set, a complete successful check cannot finish. Raven currently forwards no live state count on the automatic path and sets no search time, state or memory limit. Stop the check and use the first of these that fits:

   | | How | What the result says | Java |
   | --- | --- | --- | --- |
   | a | give the model its real limit: `n < MAX` as a guard of the step that grows | all states of the bounded model | no |
   | b | a harness module that counts steps, below | all states within N steps, as `--max-steps N` | no |
   | c | `--max-steps N`, or `engine` with `apalache` in `raven.json` | N steps, also over sets too large to enumerate or infinite | yes |
   | d | `raven quint simulate` | nothing about all states | no |

   ```quint
   module queue_bounded {
     import queue.* from "./queue"
     var steps: int
     action init8 = all { init, steps' = 0 }
     action step8 = all { steps < 8, step, steps' = steps + 1 }
   }
   ```

   `raven quint verify queue_bounded.qnt --init init8 --step step8 --invariant safe`, or in `raven.json` `"queue_bounded.qnt": {"init": "init8", "step": "step8", "verify": ["safe"]}`. Tried with 6 steps on a list that grows by one of two values: 127 states, exactly those of 6 steps (E13).

8. Pin the Raven version that has these commands. A project on a Raven branch of its own takes the branch forward first; the change here touches `cli/quint.odin`, `cli/verify*.odin` and `formal/`, so it conflicts only where that branch changed them.

Which bounded models Veil explores fully: those whose variables take finitely many values and whose choices are finite and small enough to list. Project B's 44 models also run with `--max-steps 8`, or 5 for one; all are finite, since its own TLC run visits the whole graph, and Quint translates all of them. Eight of them, every sixth, were `ok` with Veil, 19 to 323 states, 16 to 38 s the first time with four at once.
B names `--backend=apalache` itself. No project read here calls `quint verify --max-steps 8` without `--backend`, as the owner describes the second one; for it steps 2 to 7 are the procedure, and how many of its models are finite is not measured.

## 10. What of Raven's own checks changes

| Check | Now | Then |
| --- | --- | --- |
| `mise run model`, starter, `specs/init_publish.qnt` | TLC | Veil |
| `specs/verify_schedule.qnt` | TLC | Veil after the rewrite below |
| stage 3: `counter`, `kv_lease` | TLC | Veil |
| stage 5: `rate_limiter` | TLC on a copy scaled to 15, Apalache to 6 steps | Veil on the real model, all 1,156 states; the scaled copy goes |
| stage 7: `gate_controller`, `lamp_timer` | Apalache to 6 steps, TLC | Veil, all 7,255 and 52 states |
| stage 9: `tab_focus`, `bounded_layout` | Apalache to 4 and 2 steps | Veil, all 6,491 states, and 608 from `init`, 3 from `gapInit` |
| 9 source mutants, 14 witnesses | Apalache, TLC, `quint run` | `raven quint refute` with the named invariant; the mutants also with `raven quint verify`, which must say `violated` with that name |
| stage 7: "TLC cannot handle a number this big" | TLC | removed: nothing rests on it any more |

Stage 7 and stage 9 verify the witnesses with `raven quint refute`. Their replay phases still use `quint run --out-itf` to produce the traces replayed by the native runners.

Still with Java, and `java` therefore stays in this repository's `mise.toml`:

| Check | Reason |
| --- | --- |
| `verify:layout-induction` (Apalache, calls `quint` directly) | Veil gave no result in 400 s |
| one check of `counter` with `--backend tlc` in `tests/cli/main.odin` | proves that the explicit engine and its endpoint still work |

`verify_schedule`: Veil accepts neither an operator as a parameter of an action nor assignments that read each other through a definition. `set_all` takes `f: int -> int` and uses `f.get(0)` to `f.get(5)`; `part_starts`, `part_passes` and `part_fails` bind `val f = PARTS.mapBy(q => ...)` before `all` and call `set_all(f)`. Tried through Raven's module: 212 states, `safe` holds, `neverSettled` is violated.
Appendix A of raven-verify.md follows. The traces and the replay keep their form.

Hosted CI (`.github/workflows/verify.yml`): `bin/raven veil install` after `build:cli`, with `RAVEN_VEIL_HOME` in the runner's temporary directory. A cache of that directory is about 5 GB before compression; its time and the limit of the service are not measured.
Without a kept cache TLC is the better choice for a project with a few small models: `--backend tlc` in its call, or `engine` with that reason in `raven.json`.

## 11. Code

| File | Change |
| --- | --- |
| `formal/engine.odin` | new: `Engine :: enum {Veil, Tlc, Apalache}`; `Request :: struct {spec, main, init, step: string, invariants: []string}`; `choose(args) -> (Choice {path: enum {Information, As_Given, Automatic}, engine: Engine, line: string, request: Request}, err: string)` |
| `formal/ir.odin` | new: the closed reader of section 3 for the JSON of `quint compile --out`, and the writer for expressions, types and the states of a trace |
| `formal/defined.odin` | new: `wrapper(ir, request, source: string) -> (text: string, uses: []Use, err: string)` |
| `formal/verdict.odin` | new: section 7, the verdict and `message(bytes) -> string` for the errors in the file |
| `formal/discover.odin`, `scan.odin` | `Part_Kind.Refute` after `Check`, `Tool.Veil`, `Model_Config.verify` and `.refute` as names, `.engine`; the rules of section 8; the keyword `invariant` |
| `cli/veil.odin` | new: `cmd_veil`, settings, `veil_environment(tmp: string, install: bool) -> []string` (pure over a lookup, for tests; `tmp` must be absolute), readiness, `run_veil(args) -> int` with lock, hold and limit |
| `cli/veil_cache.odin` | new: hold, limit, leftovers, clean; the selection is a pure procedure over `(name, time, size)` |
| `cli/veil_posix.odin`, `cli/veil_windows.odin` | `flock` (foreign import as in `cli/publish_darwin.odin`), directory times, process test; Windows fails |
| `cli/check.odin` | new: the automatic path and `cmd_refute` |
| `cli/quint.odin` | `verify` goes through `choose`; `quint_verify_args` keeps the endpoint for runs as given; `refute`; usage |
| `cli/util.odin` | `run` with a complete environment and a procedure called every 20 s while it waits; `resolve_real_tool` for mise shims |
| `cli/compat_toml.odin` | `toml_build_dir` becomes a call of `toml_setting(text, table, key)`; same messages. An integer has kind `Other`: keep its text |
| `cli/verify.odin`, `verify_config.odin`, `verify_steps.odin`, `cli/main.odin` | section 8; `raven veil`, usage lines |

A prototype of `ir.odin` and `defined.odin` in 250 lines of Python is `.raven/veil-design/keep/w4/cond.py`; `nest.py`, `edit.py` and `total.qnt` beside it hold the cases of E11, E12 and E20. It is ignored by git and only a help: the tables of section 3 decide. It does not look at the fields of `params` and `opdef`, nor for a missing field.

`cmd_quint("verify")`, in this order:

1. No arguments, `help`, `--help`, `--version`: to Quint, as before.
2. `build_paths("prepare")`. A conflicting `.raven` or `_apalache-out` gives no verdict before any engine starts.
3. `choose`: exit 2, or for a run as given the engine line and Quint. `--backend veil` goes through 4, the directory and `TMPDIR` of 5, and 6, without compile, `wrapper` and 7; its standard output is the caller's.
4. Refuse Windows; real `quint`; `--version`; shared lock; ready, else exit 3 with `raven: no verdict: Veil is not installed; run: raven veil install (about 5 GB)`.
5. Make `.raven/veil.RANDOM` and hold its lease. Its absolute path is the children's `TMPDIR`. Remove it on normal exit and reclaim abandoned runs as in section 6. Compile, generate the wrapper, and print the engine line. The children's standard output goes to the null device.
6. Hold; run, holding every 20 s; hold; release; limit.
7. Read the verdict, print the last line.

`refute` makes the directory and runs the simulator between 3 and 4, so it needs no Veil when a violation is found. `quint --version` and `quint veil status` cost 0.2 to 0.5 s each. A failure in hold or limit is a warning on stderr: neither touches a verdict.

## 12. Experiments

2026-12-28, Darwin arm64, 12 cores, load 5 to 60 from other work, so times are upper bounds. Private installation, `~/.quint` and `~/.elan` untouched.

| | Question | Result |
| --- | --- | --- |
| E1 | Private `QUINT_HOME`, minimal `PATH`, no elan, no Java | works: cached check 0.5 s. Through a link whose target has a space: works. A mise shim of `quint` with that environment outside a project: fails |
| E2 | Damaged cache | `checker` replaced by `true`, emptied, missing, `variables.json` damaged: `failure` each time. Directory deleted: compiled again, `ok` |
| E3 | Quint's pruning | 4 directories dated ahead kept, 4 old ones deleted by one build. A checker in use for 90 s was deleted by one build; dated ahead it was kept |
| E4 | Interruption | verification killed after 9 s: `ok` afterwards. Installation killed after 40 s: Quint then refuses because of `.setup.lock`; without the file it finished in 398 s (Lean copied beforehand). Size 4.7 GB |
| E5 | No network after `quint veil install` | verdict correct, but Quint cannot fetch the evaluator that names the violated one of several invariants. Under a path with a space its `tar` fails |
| E6 | Parallel | 1 model 20 s, 4 models 49 s; the same model three times at once 24 to 35 s, all `ok` |
| E7 | Raven's checks that expect a violation | 9 source mutants with Veil: all rejected with the named invariant, 40 to 88 s each. The same and 14 witnesses with the simulator, 20,000 samples: all 23 found, 0.8 to 8.3 s each. Simulator errors (unknown name, not Boolean, division by zero, syntax) are each told apart from `violation` in the file |
| E8 | `init` without a state (a failing `assert`, a false guard) | Veil: `ok`, exit 0, `exploredStates` 0, also through Raven's module. TLC: `ok`. Simulator: an error, or `violation` without a trace |
| E9 | Undefined values, one model per operator, value missing in a reachable state | Veil: `ok` for all 17. Simulator: an error for all. TLC: an error for `get`, `nth`, `head`, `tail`, `slice` past the end, `/`, `%`, `^`, `chooseSome`, `getOnlyElement`; **`ok`** for `set`, `setBy`, `replaceAt`, `slice` with its ends reversed, `assert` |
| E10 | A module that imports the unmodified model | three modules in one file, a variable and a hidden value of an imported module, a sum type in a `match`: Quint, the simulator and Veil accept it with one `from`. Veil: `violation` with `["raven_defined"]`, variables under their own names. The second of two invariants violated: `["raven_inv2"]`. An absolute path in `from` is not found |
| E11 | Total operators with edge cases (empty and reversed ranges, double keys, empty sets, all signs of `/` and `%`) | 55 equations in one model: `ok` with the simulator and with Veil, 61 states, 13 s |
| E12 | The closed list, prototype | 713 models: 710 accepted, 3 refused, 5 s in all; the 326 texts with a condition pass Quint's type check. 47 forms in nested positions, each with a value and without: 74 of 94 judged as the simulator does, 20 refused (the 10 forms with a built-in by name, an alias, or a `let` as operator), none judged otherwise. Among them `if`, `match`, `let` and a local action as elements of `all`, and a negative index. In Veil 6 of them without a value gave `raven_defined`, 3 with a value `ok`. An instance with an override: refused. Compiled models edited by hand, 19 edits (unknown operator, node, declaration, position, one argument too many, an unknown field on a node, a definition, a module and the whole, `doc` on a node, `safe` as `temporal`, `run`, `observation` or an unknown qualifier): 19 refused. Earlier versions of the prototype let some of them pass, because they did not look at fields, numbers of arguments or the qualifier of a definition |
| E13 | Harness with imported names, and the cache key | `init8`, `step8` and an imported `safe`: `ok`, 127 states. With another text after `from` the same model was compiled again (11 s). With the link `src` two projects at different paths have equal text: the second one answered in 0.3 s |
| E14 | Raven's models through the module, `safe` | `counter` 42, `kv_lease` 4,938, `tab_focus` 6,491, `bounded_layout` 608, `gate_controller` 7,255, `lamp_timer` 52, `rate_limiter` 1,156, `init_publish` 6,594 states, 7 to 38 s with three at once. `verify_schedule`: `failure`, 212 states after the rewrite. Without `eq(..., true)` two of nine random models failed with "failed to synthesize instance"; with it these two and ten others did not |
| E15 | What Quint translates, only the first stage of Lean | random 50 of 68, B 44 of 44, the first user 7 of 7, a third project 25 of 43. 29 of the 33 failures were tried without Raven's module: 28 fail as well, one passes and is too slow with it. In 19 random accepted models that were run longer nothing else was refused; about half did not finish in 28 to 85 s |
| E16 | No Java, `--backend tlc`, `--backend apalache`, `--max-steps` | exit 1 each time, `Unable to locate a Java Runtime` |
| E17 | `TMPDIR` | relative: exit 1 without a verdict. Absolute, also with a space, quotes and `$`: `ok` |
| E18 | `PATH` with only `veil/elan/bin` and links to the 1,268 system programs | new checker built, `ok`, 8 s |
| E19 | Assignments that read each other | through a definition: refused, 3 s. Values bound with `val` first, and one `nondet` over a pair: `ok` |
| E20 | `///`, `invariant`, `true` | `quint compile` writes `doc` into the module, `var`, `def`, `typedef`, `import`, `export` and, for a sum type, one of its constructors, and the qualifier `invariant`. None of the 713 models uses either, so the count could not show that the first prototype refused them. After the change the count is the same, 710 and 3. One model with `///` everywhere, `invariant safe` and a `match` in `all`, through the module in Veil: `ok` with 6 states, `violation` of `raven_inv1`, and with an index out of range of `raven_defined`; 22 to 34 s with three at once. `--invariant true`: no `q::inv` at all. An `invariant` declared beside it does not join a run that names another one, in `run` as in `compile` |
| E21 | What Quint prints with `--out`, and values it does not check | `compile` with exit 0: the whole model on stdout (7.6 KB for 7 lines; 25 KB for `counter`, 6.5 MB for `tab_focus_spec`), nothing on stderr. Type error, unknown invariant, `--init` or `--main`, missing file: exit 1, 0 bytes on both. Parse error: 69 bytes on stdout, 0 on stderr. `errors` in the file has the explanation and place, or is empty beside `message`. `run` and `verify --backend veil`: 0 bytes on both for `ok`, `violation` and `failure`. An unknown option: only on stderr, no file. `--backend` or `--max-steps` without a value, `--max-steps` 0, -1, x, 1.5: Quint starts Apalache; an option twice: refused. `.lake/model_checkers` held two `.QuintVerify_*.tmp` of killed builds, 37 and 103 MB; Veil's own pruning skips names that start with a dot |

Not measured: Linux, hosted CI, a full download, a moved ROOT, memory of parallel compilations, an installation on a machine that has its own `elan` in a system directory, `--proofs`, Veil's verdicts on the neighbouring models beyond those named here.

## 13. Acceptance tests

`odin test formal`:

- V1 every row of both tables of section 2; both spellings; `--invariant A,B`; `spec.qnt --invariants a b`; an unknown, a missing and a second value of `--backend`; `--backend` after `--`; `--max-steps` without a value, twice, with 0, -1, `x` and 1.5; an expression, `true` or `false` as invariant, `--init` or `--step`; each option of Quint outside rule 4 alone and beside `--max-steps`: exit 2. `choose` has no input besides the arguments.
- V2 `discover`: `verify` with and without names, without `safe`, `refute`, each `engine` with the exact arguments of its `check`, each error of section 8, also `engine` without `verify`, the harness of section 9 with an imported `safe`, the same names without `verify` (exit 2 as today), the keyword `invariant`, which tool parts exist and what they block, the number of checks that need Java.
- V3 `wrapper` over recorded files of `quint compile`: a row per operator and position of section 3, with and without a value; the 47 forms of E12, of which 10 are refused; the text of the example above. `///` before the module and every kind of declaration, and `invariant safe = ...`: accepted, with the same text as without them. **The principle**: for every kind of node and declaration, and for one operator of each group, the recorded file with the kind, the operator name, the qualifier or the number of arguments changed, or with one field more or a required one less, is refused with its name and place; so are `const`, `instance` with and without an override, `assume`, a `let` as operator, an alias, a built-in by name, `chooseSome`, a temporal operator, `doc` on an expression, an invariant declared as `temporal`, `run` or `observation`, two modules of one name. The same three declared but not reached: accepted.
- V4 the verdict over recorded files: each row of section 7, truncated JSON, `violation` with exit 0, without a name, without a trace, a name nobody asked for, `raven_defined` alone and with another, `ok` with 0 states and without `exploredStates`, a simulator `violation` without a trace. The messages: `errors` with and without a place, `message` alone, neither.

`odin test cli`: V5 the environment, from a caller with `LAKE`, `LEAN_PATH`, `ELAN_HOME`, `QUINT_LEAN_DIR` and an elan on `PATH`; an `elan`, and a `lake` alone, in a system directory (the list of these directories is an argument); `TMPDIR` absolute. An active mise shim takes precedence over a later executable, and an inactive one lets the search continue.
V6 cache selection: order, limit, the 10 minutes, dates already ahead, `installing-*` neither held nor counted, each kind of leftover older and younger than one hour, a directory that vanishes. V7 settings: relative path, each forbidden character, a link with a plain name to a directory with a space, zero, a word for a number.

`tests/veil_cli.py`, with a fake `quint` that records arguments and environment and takes part in a rendezvous through files:

Run the driver without arguments for all cases or pass case names to run a subset. Any unknown name causes exit 2 before fixture setup, including when valid names are also present.

- V8 a missing Veil: exit 3, the message, no download. `install --check` leaves a snapshot of ROOT unchanged and, if not ready, names the install command on stderr; `install` in an empty directory leaves it empty. An `elan` that is not executable is not ready.
- V9 four `install` at once: one runs `veil install`, all exit 0. Installation clears a leftover `.setup.lock`, including one bearing an unrelated live PID.
- V10 installer or Rust evaluator warm-up failure, or an invalid self-check result (`small` holds, `safe` fails, missing file, repeated violated name): exit 1, no ready marker. A self-check failure prints the repair commands.
- V11 `clean` waits for a running verification and for a first `install` that has the lock but has yet to create the installation directory; `install` and `install --check` started during `clean --all` never say ready; a check of over 60 s (the fake sleeps, Raven's interval is set to 1 s by a `-define`) keeps the date of its checker ahead while the fake prunes as Quint does; a `clean --all` interrupted at each of its steps is not ready, and the next one removes the rest. Ordinary `clean` removes generated proof caches and leaves symlinked parents and their targets intact.
- V12 `refute`: the simulator finds a witness and the compile confirms that the name selects a definition. After a simulator miss, cover each Veil outcome. Exit 0 for a witness, 1 when Veil proves the invariant holds and 3 on a failed check, simulator error or signal. An invalid setting in the environment or `[veil]` exits 2 before output setup or any Quint call.
- V13 `verify`: exit codes and last line of section 4; the fake prints a text on stdout for every call with `--out`, as `compile` does, and stdout of a run that holds is still the `holds` line alone; an error that stands only in the file is on stderr; `--backend tlc`, `apalache`, `veil` and `--max-steps` pass arguments, stdout and exit code through byte for byte, and stderr after the engine line; a conflicting `.raven` starts nothing; an external build root works; the text of `raven_check.qnt` is equal from two projects at different paths; `raven verify --list` leaves a snapshot of the project unchanged and starts no `quint`.
  A missing or wrong-version Quint produces exit 3 with `no verdict:` during verification and exit 1 during installation.
  A previous result file cannot supply a verdict for the current run. Check the exact counterexample output and name when either the first or second invariant fails. Refuse imports outside the snapshot and return exit 3 if the result cannot be written.

`tests/veil_real.py`, with the real installation; without it the test **fails** and names the command:

- V14 the nine models of E14 with their exact numbers of states, and the 9 source mutants, each `violated` with its named invariant by `verify` and found by `refute`.
- V15 check each supported partial operator in isolation with a defined and an undefined input: exit 0 for the defined input, exit 3 with the operator named for the undefined input. Separate checks make a missing guard observable even when another operator also has an undefined case. Unsupported operators are refused. The 94 cases of E12 with the simulator only. The equations of E11 with Veil and the simulator. The two `init` of E8: exit 3. The second of two invariants violated: its name.
  A syntax, a type and a name error with the real Quint, for `verify` and `refute`: exit 3, stdout empty, the explanation on stderr, with line and column for the first two.
- V16 six models one after the other in a cleared private cache, then all again: the second round reuses the checker directories and binaries. Subtract two minutes from each new directory timestamp to pass Quint's eviction grace period while preserving Raven's hold. Record elapsed time alongside the reuse check. A damaged checker is an error, and `clean` repairs it.
- V17 mise's Lean 4.36.0 and an elan first on `PATH`: a new model compiles, `lean --version` of the caller and the digest of the workspace library are unchanged. For explicit `--backend veil`, check readiness before verification, assert the isolated environment in the recording fake, and use real Quint to check that the foreign Lake is never called and the caller's private test `QUINT_HOME` stays empty.
- V18 runs the starter, the migrated stages with their mutants and witnesses, the init and project verification suites, and representative direct model checks with a recording Java trap on `PATH` and in `JAVA_HOME`. The trap also disables Java in nested mise invocations. An explicit TLC check must reach the trap as a positive control.
- V19 the harness of section 9, and one step less than its bound violated.

Mutation controls, each changing one place and failing in the named way: `refute` accepts any exit 1 (V4, V12); it accepts `ok` of the simulator as "holds" (V12); `wrapper` returns `true` (V3, V15); one condition is dropped (V3, V15); an unknown operator, node, field or qualifier passes (V3); `doc` or `invariant` is refused (V3); `tools/` is deleted first (V11); `raven_inv1` is the invariant alone (V4, V15); the environment is inherited (V5, V17); hold does nothing (V16); hold is not repeated (V11); `ok` with 0 states counts (V4, V15); a name may be missing (V4); `TMPDIR` is relative (V5, V14); the path in `from` depends on the project's place (V13);
the lock is taken after the look (V11); an option outside rule 4 is ignored (V1); `--max-steps` goes to Veil (V1); `.raven-ready` is written before step 7 (V10); a missing Veil falls back to the simulator (V8); the output of `compile` is inherited, or its errors are not printed (V13, V15).

Task `test:veil` runs V8 to V19 and is part of `mise run test`; independent cases run at the same time, at most three compilations. A real installation from nothing is `mise run test:veil-install`, not part of `mise run test`.

**Tests with another `HOME`.** `tests/init_run.py` and `tests/project_verify.py` remove `RAVEN_*` and set `HOME` and `XDG_CONFIG_HOME` to a scratch directory, so neither the setting nor the default would be found. A helper `veil_home()` in `tests/_port_base_common.py` runs `bin/raven veil install --check` in the caller's environment, takes DIR's parent from the first line on stdout, and fails with the install command on exit 1. Both set `RAVEN_VEIL_HOME` to it.

**Existing tests that change.** The rest stays as it is; a change elsewhere is a fault of the code.

| Test | Change |
| --- | --- |
| `tests/adversarial/cli/expected.json`, R13, R16 to R22 | the starter's one `verify --backend tlc` becomes `--version`, `veil status`, `compile`, `verify --backend veil`. R16 (fake `quint verify` exits 6) and R22 (killed by signal 15) end with 3 instead of 6 and 143 |
| the same, Q13 (`verify "" --x`) | exit 2 and no call. Its line in `read_log` goes |
| `tests/placement_cli.py`, `test_raw_verify_prepares_and_forwards` | `--backend tlc` in its arguments, since `--out` now needs an engine |
| the same, `test_standalone_verify_explicit_endpoint_and_conflict`, `test_verify_reports_checker_start_failure_after_preparation` | `--backend apalache`; the first one expects the engine line, then `checker stderr`. The tests of a conflicting `.raven` and of the information forms stay, because preparation still comes first |
| `tests/cli/main.odin` | the starter case, with the fixture below in `test_inputs`; `main` also enters `fake_main` without `RAVEN_FAKE_LOG` when `QUINT_HOME` holds `fake.json`; the five calls with an endpoint and no `--backend` get `--backend=apalache` |
| `tests/project_verify.py` | P11 takes over R13 with the fixture; `REAL_CONFIG`, its inventory and the fake runs with `verify` use the new form; `m6` uses `raven quint refute`; `java` leaves the list of tools |
| `tests/init_run.py` | I20 without `--backend tlc`, and rows for `veil` and `quint refute`; `tlc()` becomes `violated()` with `raven quint refute`, used by `m4`, `m5`, `never-ready` and `never-refused` |
| `tests/stage3_quint_connect.py`, `stage5_contract.py`, `stage7_extract_quint.py`, `stage9_examples.py` | section 10. `RAVEN_PY_SKIP_MODEL_CHECK` keeps its meaning |

The fakes need two things. *Answers*: `fake_tool.py`, `FAKE` in `project_verify.py` and `fake_outputs` in `tests/cli/main.odin` write for `compile --out` a compiled module with `init`, `step` and `safe`, for `typecheck --out` the original declarations, and for `verify --out` `{"status": "ok", "exploredStates": 4}` or what the case says, and answer `--version` with `0.35.1` and `veil status` with 0.
*Configuration*: Veil's children get a new environment, so `FAKE_LOG` and `FAKE_CFG` of the Python fakes and `RAVEN_FAKE_*` of `tests/cli/main.odin` do not reach them, and Raven must not pass them on. The fixture is a ready `RAVEN_VEIL_HOME` (`.raven-ready`, `veil/elan/bin/elan`, an empty `quint_checkers`, a lock file) in a directory without white space, with a file `fake.json` in the installation directory that holds these values under their own names; a fake whose log variable is not set reads it below `QUINT_HOME`. Without that `fake-quint`, a link to the test program itself, would run the whole test again.

## 14. Documentation

- README: the rules and the table of invocations of section 2, the result lines and exit codes of section 4, the guide of section 9. `raven veil install`, 5 GB plus at most 5 GB of checkers; first check of a small model 10 to 40 s, slower than TLC, repeated under 1 s; TLC is the better choice on hosted CI without a kept cache and for a few small models checked once.
  That about a quarter of the models tried are not translated by Quint 0.35.0, what to do then, and which undefined values TLC does not see.
- `QUINT_USAGE`, `VERIFY_USAGE`, `ROOT_USAGE`: the new commands, exit 3, "Veil by default; every option besides SPEC, --main, --init, --step, --invariant, --invariants and --max-steps needs --backend".
- Skills `raven-quint` and `raven-ir`, both copies byte-identical: `raven quint verify` for what must hold, `raven quint refute` for witnesses and mutants, no engine and no `--max-steps` for finite models, the forms that are refused. The sentence "TLC cannot handle u32" goes.
- `AGENTS.md`: "a mutant that Apalache ... reject" becomes "that Veil ... reject"; the owner of that file must agree. raven-verify.md gets a line pointing here at 3.3 and 5.2.

## 15. Order of work

1. `formal/ir.odin`, `engine.odin`, `defined.odin`, `verdict.odin` with V1, V3, V4; the simulator cases of V15. 2. `refute` with the simulator, V12. 3. Settings, environment, `raven veil`, V5, V7 to V11. 4. The automatic path and the cache, V6, V13 to V17, V19. 5. `raven verify`, `raven.json`, V2. 6. Section 10, V18. 7. Documentation. After each step the type check of `cli` for Darwin, Linux and Windows.

Open:

- For the owner: about a quarter of the neighbouring models need an edit or an explicit TLC, because Quint does not translate them. Raven could start TLC by itself after such a failure. Not done: whether Quint fails also depends on the installation and the time given, TLC misses five kinds of undefined values, and Java would become a common need instead of an exception.
- For the owner: `verify` in `raven.json` holds names instead of arguments.
- `--max-steps N` could be served by Veil with a counting module written by Raven. Not done: it changes what an existing request runs.
- Live distinct-state counts, search time and memory limits, a limit across several `raven verify` runs, and memory of parallel compilations. A first search policy could report distinct states every 10 seconds and stop after 5 minutes, 1 million distinct states or 1 GiB of checker memory, whichever comes first. A limit stop must report the last count and exit 3. Quint 0.35.0's `--out` path suppresses intermediate output. Its native checker emits progress on stderr, but Raven would need Quint to expose that stream and cancel the checker reliably, or would need to own that process itself. Quint 0.35.0 reads Veil's `no_violation_found` without checking the termination reason, so passing an internal search bound through that result would weaken the verdict.
- Linux and hosted CI. Veil's build there is unverified.
- An existing `~/.quint` installation is not reused because its state is unknown; a user pays the disk space twice.
- Upstream: undefined values that become defaults, direct support in Quint for Lean's recursion setting, the field name `mk`, assignments that read each other, the unquoted `tar`, the fixed four checkers, the evaluator missing from `quint veil install`, a checker that takes the property at run time.
