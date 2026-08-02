# Bug: bun's global store makes `@types/*` invisible to TypeScript from inside the link store

This repo is a minimal, self-contained reproduction. `comparison/{bun,pnpm,yarn,nub}/`
are four identical workspaces, one per package manager, differing only in
which package manager installed them; each is a self-contained workspace
root with its own `web/repro.tsx` and `web/tsconfig.json`, byte-identical
across all four.

## Environment

| Package          | Version       |
|------------------|---------------|
| react-router-dom | 7.18.1        |
| @types/react     | 19.2.17       |
| TypeScript       | 7.0.2         |
| bun              | 1.4.0         |

## Error

```
repro.tsx(12,34): error TS2322: Type '{ to: string; children: string; }' is not assignable to type 'IntrinsicAttributes & DOMAttributes<Element> & RefAttributes<Element>'.
  Property 'to' does not exist on type 'IntrinsicAttributes & DOMAttributes<Element> & RefAttributes<Element>'.
```

The whole of `comparison/bun/web/repro.tsx`:

```tsx
import type { DOMAttributes, FunctionComponent, RefAttributes } from 'react'
import { NavLink } from 'react-router-dom'

// Stands in for any library generic that infers props from a component,
// e.g. styled-components / next-yak. Nothing library-specific about it.
declare function styled<TProps extends object = DOMAttributes<Element> & RefAttributes<Element>>(
  Component: FunctionComponent<TProps>,
): FunctionComponent<TProps>

const Card = styled(NavLink)

export const Usage = () => <Card to="/foo">Click</Card> // TS2322

// Minimal detector, no generics: this line is silently ACCEPTED here,
// proving NavLink is `any`. In a healthy install it errors with the real
// ForwardRefExoticComponent<NavLinkProps & RefAttributes<HTMLAnchorElement>> type.
export const probe: number = NavLink
```

`styled()` above stands in for any generic that infers a prop type from a
component argument (styled-components, next-yak, etc.). The next-yak angle was
investigated and ruled out (see "Scope" below): this is not a next-yak bug.

## Root cause

`comparison/bun/web/node_modules/react-router-dom` is a symlink into bun's
global link store:

```
comparison/bun/web/node_modules/react-router-dom
  → ~/.bun/install/cache/links/react-router-dom@7.18.1+…/node_modules/react-router-dom
```

These paths were captured against a default `~/.bun` cache; `make compare-bun`
redirects `BUN_INSTALL_CACHE_DIR` under `/tmp`, which changes only this
prefix, not the symlink-into-a-store mechanism described below.

TypeScript realpaths the symlink and type-checks react-router's `.d.mts`
files at their physical location inside the store. `--traceResolution`
confirms it:

```
Resolving module 'react' from '/home/THernandez/.bun/install/cache/links/react-router@7.18.1+…/node_modules/react-router/dist/development/dom-export.d.mts'.
```

From there, TypeScript's module resolution walks upward through the store's
own directory tree looking for a `@types/react` to satisfy react-router's
`import * as React from 'react'`:

```
…/links/react-router@7.18.1+…/node_modules/@types  ← does not exist
…/links/node_modules                                ← does not exist
…/cache/node_modules                                ← does not exist
…/install/node_modules                               ← does not exist
~/.bun/node_modules                                  ← does not exist
~/node_modules                                        ← does not exist
/home/node_modules                                    ← does not exist
/node_modules                                          ← not found
```

It never reaches the project tree. `react-router` declares `react` and
`react-dom` as **peerDependencies**, and does not depend on `@types/react`
itself, so bun never links `@types/react` next to it inside the store. The
store's `node_modules/` next to react-router contains only `cookie`,
`react`, `react-dom`, `set-cookie-parser`: no `@types/` at all.

`"react"` therefore resolves to the raw JS runtime
(`…/links/react@19.2.8-…/node_modules/react/index.js`), which has no
declaration file. This is not an `allowJs` situation: no `.d.ts` exists for
`react` at all from react-router's point of view, so the module is
implicitly `any`. The real diagnostic is:

```
TS7016: Could not find a declaration file for module 'react'.
```

which stays invisible in a normal project because it is silenced twice over:
by `skipLibCheck: true`, and independently by `noImplicitAny` being off
(there is no `strict` flag in the tsconfig).

### Why `NavLink` becomes `any`, and why `TProps` does not

Inside react-router's declarations, every use of `React.*` (e.g.
`React.ForwardRefExoticComponent<NavLinkProps & React.RefAttributes<HTMLAnchorElement>>`,
declared at `index-react-server-client-CACgcj2J.d.mts:1580`) is typed against
the untyped `react` import, so it collapses to `any`. `NavLink` itself is
`any`.

Passing that `any` into `styled<TProps extends object = …>(Component:
FunctionComponent<TProps>)` does not make `TProps` become `any`. Generic
inference only lets `any` propagate to a type parameter in a **naked**
position (`f<T>(x: T)` infers `T = any` when `x` is `any`). Here `TProps`
only appears nested inside `FunctionComponent<TProps>`. `any` is not a
callable/object type TypeScript can destructure structurally, so this
nested inference site produces **zero candidates**, and `TProps` falls back
to its declared constraint default: `DOMAttributes<Element> &
RefAttributes<Element>`. That is why `to` disappears from `Card`'s props
instead of the whole call becoming untyped.

(Verified with isolated probes outside this repro: `nested<T>(x: {p: T})`
called with an `any` value infers `T = unknown`; `noDefault<T extends
object>(x: {p: T})` infers `T = object`. Neither infers `T = any`.)

### Confirmed with `--skipLibCheck false`

```
repro.tsx(12,34): error TS2322: Type '{ to: string; children: string; }' is not assignable to type 'IntrinsicAttributes & DOMAttributes<Element> & RefAttributes<Element>'.
  Property 'to' does not exist on type 'IntrinsicAttributes & DOMAttributes<Element> & RefAttributes<Element>'.
```

is preceded by one `TS7016` per react-router declaration file that imports
`react`, e.g.:

```
../../../.bun/install/cache/links/react-router@7.18.1+…/node_modules/react-router/dist/development/dom-export.d.mts(1,24): error TS7016: Could not find a declaration file for module 'react'. '/home/THernandez/.bun/install/cache/links/react@19.2.8-…/node_modules/react/index.js' implicitly has an 'any' type.
  If the 'react' package actually exposes this module, consider sending a pull request to amend 'https://github.com/DefinitelyTyped/DefinitelyTyped/tree/master/types/react'
```

Real projects run with `skipLibCheck: true`, so this stays invisible and
only surfaces later as the TS2322 above.

## Scope

This is not specific to react-router or to any styled-component library. It
affects any linked package whose shipped `.d.ts`/`.d.mts` references a
module typed by a separate `@types/*` package that the linked package does
not itself depend on: any peer-only React library included.

Counterexample confirming the mechanism: next-yak lists `@types/react` as a
real (non-peer) dependency, so bun links `@types/react` into next-yak's own
entry in the store, and next-yak's own declarations resolve `react` fine.
Widening a consuming generic's accepted component type (e.g. adding
`React.ForwardRefExoticComponent` to a `StyledFn` union) fixes nothing here:
in a healthy install `styled(NavLink)` already infers correctly, because
`ForwardRefExoticComponent` is callable and structurally satisfies
`FunctionComponent<TProps>`. The bug is entirely in how `@types/*` becomes
unreachable from inside the link store, not in any one library's type
signature.

## Reproduction

```sh
git clone <repo>
cd bun-workspace-ts-types-repro
make compare-bun    # exits 2 with TS2322
```

Observed output:

```
cd comparison/bun && rm -rf node_modules web/node_modules bun.lock && BUN_INSTALL_CACHE_DIR=/tmp/bun-workspace-ts-types-repro-bun-cache bun install
bun install v1.4.0-canary.1 (65c47c806)

22 packages installed [1131.00ms]
cd comparison/bun/web && ./node_modules/.bin/tsc
repro.tsx(12,34): error TS2322: Type '{ to: string; children: string; }' is not assignable to type 'IntrinsicAttributes & DOMAttributes<Element> & RefAttributes<Element>'.
  Property 'to' does not exist on type 'IntrinsicAttributes & DOMAttributes<Element> & RefAttributes<Element>'.
```

`comparison/bun/bunfig.toml` sets `globalStore = true`, which is the
triggering condition. Remove that file, re-run `bun install` inside
`comparison/bun`, and `make compare-bun` passes.

## Comparison across package managers

To find out whether this is bun-specific, the same workspace shape and the
same exact dependency versions (`react-router-dom@7.18.1`,
`@types/react@19.2.17`, `typescript@7.0.2`) were installed under pnpm, yarn,
and nub instead of bun, in `comparison/pnpm/`, `comparison/yarn/`, and
`comparison/nub/` (each a self-contained workspace root alongside
`comparison/bun/`, so none can pollute another's install). Every
`web/repro.tsx` and `web/tsconfig.json` under `comparison/*` is a
byte-identical copy of `comparison/bun/web`'s files. Versions used: pnpm
`11.18.0`, yarn `1.22.22` (classic; see below for why `4.9.2` could not be
tested), nub `0.6.0`, all invoked directly from `PATH` except yarn 4.x,
fetched on demand via `corepack yarn@4.9.2` (`corepack 0.35.0`).

A bun workspace is required to trigger the bug at all: bun always links a
workspace's dependencies through an isolated `node_modules/.bun` store,
regardless of `globalStore`, so a passing and a failing bun workspace
install both have an identical `node_modules/.bun/node_modules/` containing
`@types/`. The single variable is whether the per-package directory inside
`node_modules/.bun` is a real directory (`globalStore` unset: TypeScript's
upward walk reaches `node_modules/.bun/node_modules/@types/react` without
leaving the project) or a symlink out to `~/.bun/install/cache/links/`
(`globalStore = true`: the walk leaves the project tree at the first hop and
never returns). A single bun package with no `workspaces` field gets a flat
`node_modules` either way, so `globalStore` changes nothing observable to
TypeScript there.

| package manager | setting | dependency realpath inside project? | result |
|------------------|---------------------------------------|:---:|--------|
| bun              | workspace, `globalStore` unset        | yes | bug does not reproduce |
| bun              | workspace, `globalStore = true`       | **no** | **bug reproduces** (TS2322, `probe` silently accepted) |
| bun              | single package (no `workspaces`), `globalStore` unset | yes | bug does not reproduce |
| bun              | single package (no `workspaces`), `globalStore = true` | yes | bug does not reproduce |
| pnpm 11.18.0     | defaults                              | yes | bug does not reproduce |
| pnpm 11.18.0     | `public-hoist-pattern=` (empty), `.npmrc` | yes | bug does not reproduce |
| pnpm 11.18.0     | `node-linker=hoisted`                 | yes | bug does not reproduce |
| yarn 1.22.22 (classic) | defaults (flat, hoisted; only mode this version has) | yes | bug does not reproduce |
| yarn 4.9.2 (berry) | `nodeLinker: node-modules` / `pnpm` / `pnp` | not measured | **not comparable** (install fails before `tsc` ever runs, see below) |
| nub 0.6.0        | defaults (`--node-linker isolated`)   | **no** | **bug reproduces** (TS2322, `probe` silently accepted) |
| nub 0.6.0        | `--node-linker hoisted`               | yes | bug does not reproduce |

"Bug does not reproduce" means `repro.tsx(12,34)` type-checks fine (`to` is a
valid prop on `Card`) and the `probe` line at the bottom of `repro.tsx`
correctly errors with the real
`ForwardRefExoticComponent<NavLinkProps & RefAttributes<HTMLAnchorElement>>`
type, e.g.:

```
repro.tsx(17,14): error TS2322: Type 'ForwardRefExoticComponent<NavLinkProps & RefAttributes<HTMLAnchorElement>>' is not assignable to type 'number'.
```

"Bug reproduces" means the exact same `repro.tsx(12,34)` `TS2322` as bun's
own broken row, with `probe` silently accepted rather than erroring, e.g.
for nub's default:

```
repro.tsx(12,34): error TS2322: Type '{ to: string; children: string; }' is not assignable to type 'IntrinsicAttributes & DOMAttributes<Element> & RefAttributes<Element>'.
  Property 'to' does not exist on type 'IntrinsicAttributes & DOMAttributes<Element> & RefAttributes<Element>'.
```

`tsc` still exits non-zero on every "does not reproduce" row, because that
`probe` error is expected/healthy, not the bug. Neither pnpm nor yarn
classic reproduces the original bug in any variant tested. **nub does**, in
its default configuration, with no opt-in flag required.

### Commands to reproduce the bun side

Defaults (the committed state of `comparison/bun/`):

```sh
cd comparison/bun
BUN_INSTALL_CACHE_DIR=/tmp/bun-workspace-ts-types-repro-bun-cache bun install
cd web && ./node_modules/.bin/tsc
```

or, from the repo root: `make compare-bun`.

### Commands to reproduce the pnpm side

Defaults (the committed state of `comparison/pnpm/`):

```sh
cd comparison/pnpm
pnpm install --store-dir /tmp/bun-workspace-ts-types-repro-pnpm-store
cd web && ./node_modules/.bin/tsc
```

or, from the repo root: `make compare-pnpm`.

`public-hoist-pattern=` (not committed, apply by hand):

```sh
cd comparison/pnpm
rm -rf node_modules web/node_modules pnpm-lock.yaml
echo 'public-hoist-pattern=' > .npmrc
pnpm install --store-dir /tmp/bun-workspace-ts-types-repro-pnpm-store-v2
cd web && ./node_modules/.bin/tsc
rm ../.npmrc  # cleanup
```

`node-linker=hoisted` (not committed, apply by hand). Note: setting
`node-linker=hoisted` in `.npmrc` at the workspace root was observed to have
**no effect** in pnpm 11.18.0 (`node_modules/.modules.yaml` still read
`nodeLinker: isolated` after install); passing it as a CLI flag worked:

```sh
cd comparison/pnpm
rm -rf node_modules web/node_modules pnpm-lock.yaml
pnpm install --store-dir /tmp/bun-workspace-ts-types-repro-pnpm-store-v3 --config.node-linker=hoisted
cd web && ../node_modules/.bin/tsc   # hoisted linker puts .bin at the workspace root, not web/node_modules/.bin
```

### Commands to reproduce the yarn side

Defaults (the committed state of `comparison/yarn/`), yarn classic 1.22.22
resolved via corepack's built-in fallback (no `packageManager` field is
pinned, matching what a bare `yarn install` does on a machine that has never
pinned a version):

```sh
cd comparison/yarn
YARN_CACHE_FOLDER=/tmp/bun-workspace-ts-types-repro-yarn-cache yarn install --no-lockfile
cd web && ./node_modules/.bin/tsc
```

or, from the repo root: `make compare-yarn`.

`comparison/yarn/web/package.json` adds one field beyond the other
`comparison/*/web/package.json` files: `"version": "0.0.0"`. Yarn classic's
workspace resolver silently drops (with only a warning) any workspace member
package lacking a `version` field, so without it nothing is installed for
`web` at all. This is metadata only; it does not change which dependency
versions are installed.

Yarn 4.x (berry) could not be run to completion in this environment; see
"yarn berry (4.x): blocked, not measured" below for why, and for the exact
`.yarnrc.yml` used for each `nodeLinker` attempt before the install failed.

### Commands to reproduce the nub side

Defaults (the committed state of `comparison/nub/`), redirecting nub's
global store/cache under `/tmp` so the user's real `~/.local/share/nub` and
`~/.cache/nub` are untouched:

```sh
cd comparison/nub
XDG_DATA_HOME=/tmp/bun-workspace-ts-types-repro-nub-data XDG_CACHE_HOME=/tmp/bun-workspace-ts-types-repro-nub-cache nub --cwd . install
cd web && ./node_modules/.bin/tsc
```

or, from the repo root: `make compare-nub`.

`--node-linker hoisted` (not committed, apply by hand):

```sh
cd comparison/nub
rm -rf node_modules web/node_modules
XDG_DATA_HOME=/tmp/bun-workspace-ts-types-repro-nub-data-v2 XDG_CACHE_HOME=/tmp/bun-workspace-ts-types-repro-nub-cache-v2 nub --cwd . install --node-linker hoisted
cd web && ./node_modules/.bin/tsc
```

Installing without `XDG_CACHE_HOME` redirected produces a one-time warning
(`global virtual store dir is on a different volume than 'storeDir'`) and
falls back to per-file copy instead of the usual hardlink; this changes only
the link mechanism into the global cache, not the fact that the cache itself
sits outside the project, so it does not affect the result.

### Structural difference, as measured

`readlink -f comparison/pnpm/node_modules/.pnpm` resolves to itself:
`.pnpm` is a real directory inside the project, never a symlink out of it.
`readlink -f comparison/pnpm/web/node_modules/react-router-dom` resolves to
`comparison/pnpm/node_modules/.pnpm/react-router-dom@7.18.1_.../node_modules/react-router-dom`,
also inside the project tree. pnpm's content-addressable store (at whatever
`--store-dir` points to) only supplies the original file content by hard
link; the per-package directories TypeScript actually type-checks
(`node_modules/.pnpm/<pkg>@<version>/node_modules/<pkg>`) are always real
paths under the project's own `node_modules`. This is the opposite of bun
with `globalStore = true`, where the equivalent per-package directory inside
`node_modules/.bun` is a symlink out to `~/.bun/install/cache/links/...`,
outside the project.

`--traceResolution`, filtered to how `react` resolves from
`react-router`'s `.d.mts` under pnpm defaults, shows the hit:
`.pnpm/react-router@7.18.1_.../node_modules/@types` does not exist (react-router's
own flattened `node_modules`, same as bun's store, contains only `cookie`,
`react`, `react-dom`, `set-cookie-parser`, no `@types/`), but the walk's next
step, `.pnpm/node_modules/@types/react`, does exist and resolves to
`.pnpm/@types+react@19.2.17/node_modules/@types/react`. `node_modules/.pnpm/node_modules`
is pnpm's own internal flat-fallback directory: it unconditionally contains a
symlink for every package resolved anywhere in the workspace's dependency
graph (confirmed by listing it: `@types`, `cookie`, `csstype`, `react`,
`react-dom`, `react-router`, `react-router-dom`, `scheduler`,
`set-cookie-parser`, `typescript`, `web` were all present), and it sits
directly on TypeScript's ancestor-`node_modules` walk up from
`.pnpm/react-router@.../node_modules/react-router`. Because `web`'s own
`package.json` declares `@types/react` as a devDependency, `@types/react` is
present in that graph, lands in this fallback directory, and stays reachable
because nothing in the pnpm-default resolution chain ever leaves the
project's own `node_modules/.pnpm` tree the way bun's `globalStore` link
does. pnpm survives because no mode of it resolves a dependency's realpath
outside the project, not because of any hoist-pattern setting:
`pnpm config get public-hoist-pattern` returned `undefined` on this install
(11.18.0), not `@types/*`, and disabling `hoist-pattern=`/`hoist=false` in
`.npmrc` changes nothing either, since neither governs pnpm's always-on
internal flat-fallback directory.

Yarn classic has only flat hoisting: `@types/react` sits at
`comparison/yarn/node_modules/@types/react`, a real directory and a direct
ancestor of `react-router-dom`'s own real, in-project location, so there is
no mechanism that could place a dependency's realpath outside it.

nub, by default (`--node-linker isolated`), resolves
`comparison/nub/web/node_modules/react-router-dom` through two symlink hops
out to `$XDG_CACHE_HOME/nub/pm/store/...` (by default `~/.cache/nub/pm/store/...`).
Its `node_modules/.store/node_modules/@types/react` flat-fallback layer
exists, nub's equivalent of pnpm's, but is built from the same
outward-pointing symlinks, so it is exactly as unreachable as everything
else, and this is nub's default and only isolated-mode behavior, not an
opt-in setting; only `--node-linker hoisted` sidesteps the store entirely
and behaves like npm's flat hoisting (confirmed healthy above).

### yarn berry (4.x): blocked, not measured

Yarn 4.9.2 was fetched via `corepack yarn@4.9.2` (no `packageManager` field
was pinned in any committed file) and tried against all three `nodeLinker`
values this project's exact dependency set supports (`node-modules`, `pnpm`,
`pnp`, each via a throwaway, uncommitted `.yarnrc.yml`). All three failed
identically, before `tsc` ever ran, during yarn's own fetch/link step:

```
Error: typescript@patch:typescript@npm%3A7.0.2#optional!builtin<compat/typescript>::version=7.0.2&hash=5786d5: ENOENT: no such file or directory, lstat '/node_modules/typescript/lib/_tsc.js'
```

Yarn berry unconditionally applies a builtin compatibility patch to any
`typescript` dependency (`compat/typescript`), regardless of `nodeLinker`,
and that patch throws on `typescript@7.0.2`'s package layout
(`"preferUnplugged": true`, a `bin/tsc` that wraps a separate
`@typescript/typescript-linux-x64` native binary rather than the classic
pure-JS `lib/tsc.js` bundle yarn's patch expects). This is confirmed
environment-independent: swapping only the `typescript` version to a stable
`5.7.2` in the same `comparison/yarn/web/package.json`, with the exact same
`.yarnrc.yml` and cache settings, installs cleanly under all three
`nodeLinker` values. The blocker is yarn berry's compat patch versus
TypeScript 7's native package layout, not this repro's workspace shape or
any setting under test. Per the plan for this comparison, this was not
chased further (it is orthogonal to the realpath question this comparison
exists to answer); the three yarn berry rows are recorded as not
comparable rather than guessed at.

### Verdict: bun is not the only package manager where this reproduces

bun is not the only package manager where this reproduces. nub 0.6.0, in its
default configuration, with no opt-in flag, reproduces the identical failure
(`TS2322` at `repro.tsx(12,34)`, `probe` silently accepted) for the identical
structural reason: a dependency's realpath resolving outside the project
tree, into a store that has no path back in. pnpm (all three variants
tested) and yarn classic do not reproduce it, for the same structural fact
in reverse: neither has any mode, tested here, that resolves a dependency's
realpath outside the project. Yarn berry's three `nodeLinker` modes could
not be measured at all, for reasons unrelated to this question (see above),
and are not counted either way. The variable that predicts the bug across
every package manager tested is whether the package manager ever places a
dependency's realpath outside the project tree, not which package manager it
is.

## Workarounds

**Option 1, confirmed working: map `react` to the project's own types**

In `comparison/bun/web/tsconfig.json`:

```json
{
  "compilerOptions": {
    "paths": {
      "react": ["./node_modules/@types/react"]
    }
  }
}
```

(TypeScript 7 removed `baseUrl`; `paths` alone is sufficient.) This restores
the real `ForwardRefExoticComponent<NavLinkProps & RefAttributes<...>>` type.
Confirmed: with this mapping in place, the TS2322 on `Usage` is gone, and the
`probe` line at the bottom of `repro.tsx` now correctly errors instead of
silently passing:

```
repro.tsx(17,14): error TS2322: Type 'ForwardRefExoticComponent<NavLinkProps & RefAttributes<HTMLAnchorElement>>' is not assignable to type 'number'.
```

**Option 2, confirmed working: disable the global store**

Remove `globalStore = true` from `comparison/bun/bunfig.toml` (or set it to
`false`) and reinstall. bun then writes
`node_modules/.bun/node_modules/@types/react` inside the project, which the
upward walk reaches.

**Do not work:**

- `preserveSymlinks: true` does not fix this: it fails differently, with
  `TS2305: Module '"react-router-dom"' has no exported member 'NavLink'`.
- `skipLibCheck` changes nothing about module resolution, it only silences
  the underlying `TS7016`.
- bun's `install.publicHoistPattern` cannot fix this either: per bun's own
  docs it hoists into the project's `node_modules`, which packages resolved
  from inside the global store have no path back to.

## Upstream context

bun documents this exact resolution-path change under "Tradeoffs →
Phantom-dependency fallback" at https://bun.com/docs/pm/global-store, but
frames it purely as a runtime `require()` phantom-dependency issue and never
mentions TypeScript or `@types/*`. `globalStore` was added in
https://github.com/oven-sh/bun/pull/29489 and is not flagged experimental.

pnpm solved the same class of problem package-manager-side by hoisting
`@types/*` through a default `public-hoist-pattern`:
https://github.com/pnpm/pnpm/issues/2628. bun's `publicHoistPattern`
defaults to `[]`.

TypeScript's realpath-based module resolution for symlinks has been open
since https://github.com/microsoft/TypeScript/issues/9091 (2016) and is not
expected to change.

Closest existing bun issue, same subsystem but a different trigger, closed
as duplicate: https://github.com/oven-sh/bun/issues/26140.
