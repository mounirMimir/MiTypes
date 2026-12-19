# MiTypes

Type-level utilities for Luau: `Partial`, `Required`, `ReadOnly`, `FlattenTable`, `Clean` and more.
Everything runs in the type checker; at runtime the module returns `nil`.

Built on type functions, so it needs Luau's new type solver.

> **Alpha:** this is a testing release. Names and behaviour may still change
> before 0.1.0, so please report anything that looks wrong.

## Installation

```sh
pesde add mimir/mitypes
```

## Usage

```luau
local MiTypes = require(path.to.MiTypes)

type Config = { name: string, volume: number, sound: { id: string } }

type ConfigPatch = MiTypes.DeepPartial<Config>
-- { name: string?, volume: number?, sound: { id: string? }? }
```

## API

`Partial`, `Required`, `ReadOnly`, `ReadWrite` and their `Deep*` versions take
a table type, or a union / intersection of table types (`Partial<A | B>` is
`Partial<A> | Partial<B>`). Anything else at the top level is an error, `nil`
included: `Partial<Config?>` fails with "expected table got nil", so write
`Partial<Config>?` instead. `FlattenTable` and `Clean` take any type and return
what they can't simplify unchanged.

Indexers count as fields: `Partial<{ [string]: number }>` is
`{ [string]: number? }`, so `DeepPartial` on an array makes its elements
optional too (`{ { x: number } }` becomes `{ { x: number? }? }`).

The `Deep*` functions and `Clean` also work on recursive types such as
`type Node = { value: number, next: Node? }`: the result is recursive too.

Tables with a metatable, such as class instances, keep it: only their own
fields change, so methods are still there. Calling a method whose `self` is
the original class on a changed value is a type error, which is correct: a
`Partial<Enemy>` may be missing fields `Enemy:Damage` relies on, and a
`ReadOnly<Enemy>` can't be written to.

### Optional and required

| Type function | Example | Result |
|---|---|---|
| `Partial<T>` | `Partial<{ a: number, b: string }>` | `{ a: number?, b: string? }` |
| `DeepPartial<T>` | `DeepPartial<{ a: number, b: { c: string } }>` | `{ a: number?, b: { c: string? }? }` |
| `Required<T>` | `Required<{ a: number?, b: string }>` | `{ a: number, b: string }` |
| `DeepRequired<T>` | `DeepRequired<{ a: number?, b: { c: string? }? }>` | `{ a: number, b: { c: string } }` |

`Partial` doesn't add `nil` to a type that already allows it (`number?`,
`unknown`, `any`). `Required` turns a field that is only `nil` into `never`.

`DeepRequired` on a recursive type like `Node` makes every `next` required,
so no finite value fits the result.

### Read and write access

| Type function | Example | Result |
|---|---|---|
| `ReadOnly<T>` | `ReadOnly<{ a: number, write w: string }>` | `{ read a: number }` |
| `DeepReadOnly<T>` | `DeepReadOnly<{ a: number, b: { c: string } }>` | `{ read a: number, read b: { read c: string } }` |
| `ReadWrite<T>` | `ReadWrite<{ read a: number, write w: string }>` | `{ a: number, w: string }` |
| `DeepReadWrite<T>` | `DeepReadWrite<{ read a: number, b: { read c: string } }>` | `{ a: number, b: { c: string } }` |

`ReadOnly` removes write-only properties, since nothing readable is left.
`ReadWrite` keeps properties that already have both sides as they are, even when the two types differ.

Indexers stay writable: Luau doesn't support read-only indexers yet, so
`ReadOnly<{ [string]: number }>` still allows `t.x = 1`. `DeepReadOnly` still
makes the tables stored in them read-only.

### Merging and simplifying

| Type function | Example | Result |
|---|---|---|
| `FlattenTable<T>` | `FlattenTable<{ a: number } & { b: string }>` | `{ a: number, b: string }` |
| | `FlattenTable<({ a: number } \| { b: string }) & { c: boolean }>` | `{ a: number, c: boolean } \| { b: string, c: boolean }` |
| | `FlattenTable<{ x: number } & { x: number? }>` | `{ x: number }` |
| `Clean<T>` | `Clean<(number \| string) & (string \| number)>` | `number \| string` |
| | `Clean<{ x: "a" \| string }>` | `{ x: string }` |
| `Negate<T>` | `Negate<string>` | `~string` |

`FlattenTable` merges an intersection of tables into one table:
- fields present in several tables are intersected, then cleaned
- unions are distributed: `(A | B) & C` becomes `(A & C) | (B & C)`
- non-table members (functions, primitives) stay intersected with the result
- indexers with the same key type have their value types intersected; when the key types differ, the first indexer is kept
- a table without a metatable takes the other's; tables with different metatables can't share one, so they stay intersected (`FlattenTable<A & B>` is `A & B`) rather than losing methods

`Clean` removes redundancy without changing what a type means, inside table properties and indexers too:

| Rule | Example | Result |
|---|---|---|
| duplicates, in any order | `string \| string` | `string` |
| absorption | `number & (number \| nil)` | `number` |
| literals covered by their primitive | `"a" \| string`, `"a" & string` | `string`, `"a"` |
| `never` and `unknown` | `string \| never`, `string & unknown` | `string` |
| | `string \| unknown`, `string & never` | `unknown`, `never` |

It leaves alone what it can't prove is redundant, such as `number & string` or `"a" | "b"`.

`Negate` works on any type except tables, which Luau can't negate. Negating
twice gives back the original type: `Negate<Negate<string>>` is `string`.

## Credits

Based on [TypeForge](https://github.com/typeforge-luau/typeforge) by Cameron P Campbell.

## License

MIT, see [LICENSE](LICENSE).
