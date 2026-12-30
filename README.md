# roc-msgpack

MessagePack (https://msgpack.org) for Roc. `MsgPack.encode` and `MsgPack.parse` use the codec protocol of the compiler (`encoder_for`, `parser_for`), so every record, tuple, tag union, list, set, `Dict` and number has an encoding with no code, as with `Json`. The bytes are plain MessagePack with no header or version byte, so any MessagePack reader can read them.

## Use it

Name the bundle of a release in the header of your app or package. The URL of each release is on its release page.

```roc
app [main!] {
	pf: platform "<your platform>",
	msgpack: "https://github.com/Karakatiza666/roc-msgpack/releases/download/0.1.0/HASH.tar.zst",
}

import msgpack.MsgPack
```

Roc downloads the bundle at the first build (this needs a network connection), checks its hash, and keeps it in its cache (`$XDG_CACHE_HOME/roc/packages/HASH/`, else `~/.cache/roc/packages/HASH/`). Later builds do not download it again.

The package needs the Roc nightly that `package/main.roc` names (`roc: "nightly-..."`).

## Example

```roc
Laps : { best : I64, laps : List(I64), note : Try(Str, [Missing]) }

laps : Laps
laps = { best: 61, laps: [61, 64], note: Err(Missing) }

# 82 A4 62 65 73 74 3D ...: a map of 2 fields, as `note` is absent
bytes = MsgPack.encode(laps)

back : Try(Laps, MsgPack.Err)
back = MsgPack.parse(bytes)
```

## API

| Name | Type | What it does |
|---|---|---|
| `MsgPack.encode` | `a -> List(U8) where [a.MsgPack.Encodable([])]` | The bytes of a value. It never fails. |
| `MsgPack.parse` | `List(U8) -> Try(a, MsgPack.Err) where [a.MsgPack.Parseable(MsgPack.Err)]` | One value of the type, then no more bytes. |
| `MsgPack.parse_prefix` | `List(U8) -> Try({ value : a, rest : U64 }, MsgPack.Err) where [a.MsgPack.Parseable(MsgPack.Err)]` | The value at the start of the bytes, and the offset after it. |
| `MsgPack.parse_declared_count` | `List(U8) -> Try(a, MsgPack.Err) where [a.MsgPack.Parseable(MsgPack.Err), a.MsgPack.Encodable([])]` | As `parse`, and also reads the declared-count form (see below). |
| `MsgPack.encode_declared_count` | `a -> List(U8) where [a.MsgPack.Encodable([])]` | The bytes in the declared-count form, for test data. |
| `MsgPack.Err` | `[InvalidMsgPack(U64), MissingField]` | `InvalidMsgPack(at)`: the bytes are not a value of the type at byte `at`. `MissingField`: a required record field is absent. |
| `a.MsgPack.Encodable(err)`, `a.MsgPack.Parseable(errs)` | aliases | The `where` clauses for a function that is generic over the type. |

## The bytes

| Shape | Bytes |
|---|---|
| `U8` to `U64`, non-negative `I8` to `I64` | the shortest of positive fixint, `uint 8/16/32/64` |
| negative `I8` to `I64` | the shortest of negative fixint, `int 8/16/32/64` (any width is read) |
| `U128`, `I128`, `Dec` | `bin 8` of 16 little-endian bytes (`Dec` as its `I128` attos) |
| `F32`, `F64` | `float 32`, `float 64` |
| `Bool` | `true` (`0xC3`), `false` (`0xC2`) |
| `Str` | `str` (fixstr, `str 8/16/32`), UTF-8 (checked on read) |
| `List`, `Set`, tuple | `array` of the items (the length of a tuple must match its type) |
| record | `map` from field name to value. Any order is read. A field that the type does not have is skipped. An absent `?:` or `Try(_, [Missing])` field is not written. |
| tag union | `array`: the tag name, then its payloads |
| `Dict` | `map`, each key by its own encoding |

A number is read at any width that holds it, and refused when it does not fit the type, so an `I64` or a `U64` above 2^53 is exact. A count (array, map) larger than the bytes left is `InvalidMsgPack`, so a bad count cannot ask for memory that the input does not hold. Trailing bytes are invalid. Values survive added, removed and reordered fields. Give the version of a stored value in its key, as the bytes have no version.

## Limits

Bytes from outside cannot make a read ask for memory or stack out of proportion to them.

- A list or dict of at most 16 entries gets its room from its header. A longer one grows while it is read, so the counts of headers that are not followed by their entries ask for no memory.
- Lists and maps nest at most 128 deep, else `InvalidMsgPack` at the first header that is deeper. A record, a dict, a list, a tuple and a tag are one level each, so a tag with a record payload is two. This also holds for the value of an unknown field.

So a read refuses some valid data: a value of more than 128 levels, such as a linked list of more than 127 links as tags, or a tree of more than 64 nodes from root to leaf with each node a tag that holds its children in a list. `encode` writes such a value. In the declared-count form, a record that has no field written cannot be told apart from a record that holds the next one, so a list of more than 127 such records is refused too.

These limits are those of `parse`, `parse_declared_count` and `parse_prefix`. Code that runs `parser_for` itself gets no depth limit, and the state of the parser is a record, not the offset as in 0.1.0: use `parse_prefix` instead.

## The declared-count form

Some writers put the number of fields that the type declares in the map header of a record, also the absent `?:` and `Try(_, [Missing])` fields, and then write only the present fields. Such bytes are not valid MessagePack. `parse_declared_count` reads them:

1. It reads strictly first, so valid MessagePack gives the same value as `parse`.
2. Only when that fails, it reads again and takes a map as ended at the end of the bytes, at a key place that holds no `str`, or at a key that is not a field of the record.
3. It keeps that value only if `encode_declared_count` writes exactly the same bytes for it. Else it gives the error of the strict read.

One case is not read: a child record with an absent field whose name is also the next key of its parent.

## Tests

```sh
roc test -j1 --specialize=yes tests/main.roc
```

`scripts/release.sh VERSION` makes the bundle of a release (`roc bundle`) and checks it from a local server in an empty Roc cache.

## License

The Universal Permissive License (UPL), Version 1.0. See `LICENSE`.
