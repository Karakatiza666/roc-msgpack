import msgpack.MsgPack

## The two limits of the reader: a list or dict gets its room from its header only up to
## `max_counted` entries, and lists and maps nest at most `max_depth` deep. Hostile input of
## 1 KB, 100 KB and 1 MB is an error. A count or length above the input asks for no memory.
LimitTests :: [].{}

# A type of each way to recurse.
Tree := [Node(List(Tree))].{
	is_eq : _
	encoder_for : _
	parser_for : _
}

Chain := [End, Link(Chain)].{
	is_eq : _
	encoder_for : _
	parser_for : _
}

Nest := [Nest(Dict(U8, Nest))].{
	is_eq : _
	encoder_for : _
	parser_for : _
}

Big : { a : (U64, U64, U64, U64, U64, U64, U64, U64), b : (U64, U64, U64, U64, U64, U64, U64, U64) }

sizes : List(U64)
sizes = [1000, 100000, 1000000]

# `size` bytes: `head`, then `filler` to the end.
filled : List(U8), U8, U64 -> List(U8)
filled = |head, filler, size| head.concat(List.repeat(filler, size - head.len()))

# A header of 5 bytes with the count or length `count`.
header : List(U8), U8, U64 -> List(U8)
header = |out, kind, count| MsgPack.be_out(out.append(kind), count, 4)

# `times` copies of `unit`, then `leaf`.
repeated : List(U8), U64, List(U8) -> List(U8)
repeated = |unit, times, leaf| {
	var $out = List.with_capacity(unit.len() * times + leaf.len())
	for _ in 0.U64..<times {
		$out = $out.concat(unit)
	}
	$out.concat(leaf)
}

# ------------------------------------------------------------------ counts above the input

flat : List(U8) -> Try(List(Big), MsgPack.Err)
flat = |bytes| MsgPack.parse(bytes)

three : List(U8) -> Try(List(List(List(Big))), MsgPack.Err)
three = |bytes| MsgPack.parse(bytes)

dict : List(U8) -> Try(Dict(U64, Big), MsgPack.Err)
dict = |bytes| MsgPack.parse(bytes)

text : List(U8) -> Try(Str, MsgPack.Err)
text = |bytes| MsgPack.parse(bytes)

wide : List(U8) -> Try(U128, MsgPack.Err)
wide = |bytes| MsgPack.parse(bytes)

one_field : List(U8) -> Try({ n : U8 }, MsgPack.Err)
one_field = |bytes| MsgPack.parse(bytes)

# A list and a dict whose count is the bytes left, which are all `nil`.
expect sizes.all(|size| flat(filled(header([], 0xdd, size - 5), 0xc0, size)) == Err(InvalidMsgPack(5)))

expect sizes.all(|size| dict(filled(header([], 0xdf, size - 5), 0xc0, size)) == Err(InvalidMsgPack(5)))

# Three levels, each with the bytes left as its count.
expect sizes.all(
	|size| three(filled(header(header(header([], 0xdd, size - 5), 0xdd, size - 10), 0xdd, size - 15), 0xc0, size)) == Err(InvalidMsgPack(15)),
)

# A count above the bytes left is refused at the end of its header.
expect sizes.all(|size| flat(filled(header([], 0xdd, size), 0xc0, size)) == Err(InvalidMsgPack(5)))

expect sizes.all(|size| dict(filled(header([], 0xdf, 4294967295), 0xc0, size)) == Err(InvalidMsgPack(5)))

# A `str 32` and a `bin 32` whose length is above the input, as a value and in an unknown field
# (`x`), which the reader skips.
expect sizes.all(
	|size|
		[0xdb, 0xc6].all(
			|kind| {
				value = filled(header([], kind, size), 'a', size)
				field = filled(header([0x81, 0xa1, 'x'], kind, 4294967295), 'a', size)
				text(value).is_err() and wide(value).is_err() and one_field(field).is_err()
			},
		),
)

# ------------------------------------------------------------------ depth

tree : List(U8) -> Try(Tree, MsgPack.Err)
tree = |bytes| MsgPack.parse(bytes)

chain : List(U8) -> Try(Chain, MsgPack.Err)
chain = |bytes| MsgPack.parse(bytes)

nest : List(U8) -> Try(Nest, MsgPack.Err)
nest = |bytes| MsgPack.parse(bytes)

# A level of `Tree` is the array of the tag and the list: 2 levels, 7 bytes.
tree_of : U64 -> List(U8)
tree_of = |nodes| repeated([0x92, 0xa4, 'N', 'o', 'd', 'e', 0x91], nodes - 1, [0x92, 0xa4, 'N', 'o', 'd', 'e', 0x90])

# A level of `Chain` is the array of the tag, 6 bytes. The leaf is one more.
chain_of : U64 -> List(U8)
chain_of = |links| repeated([0x92, 0xa4, 'L', 'i', 'n', 'k'], links, [0x91, 0xa3, 'E', 'n', 'd'])

# A level of `Nest` is the array of the tag and the dict: 2 levels, 8 bytes.
nest_of : U64 -> List(U8)
nest_of = |nodes| repeated([0x92, 0xa4, 'N', 'e', 's', 't', 0x81, 0x01], nodes - 1, [0x92, 0xa4, 'N', 'e', 's', 't', 0x80])

# 128 levels read, 129 do not. The error is at the first header that is too deep.
expect tree(tree_of(64)).is_ok()

expect tree(tree_of(65)) == Err(InvalidMsgPack(64 * 7))

expect chain(chain_of(127)).is_ok()

expect chain(chain_of(128)) == Err(InvalidMsgPack(128 * 6))

expect nest(nest_of(64)).is_ok()

expect nest(nest_of(65)) == Err(InvalidMsgPack(64 * 8))

# A recursive value of 1 KB, 100 KB and 1 MB: an error, not a stack overflow.
expect sizes.all(
	|size|
		tree(tree_of(size // 7)) == Err(InvalidMsgPack(64 * 7))
			and chain(chain_of(size // 6)) == Err(InvalidMsgPack(128 * 6))
			and nest(nest_of(size // 8)) == Err(InvalidMsgPack(64 * 8)),
)

# The same with headers that each declare the bytes left.
expect sizes.all(
	|size| {
		var $out = []
		while $out.len() + 11 <= size {
			$out = header($out.concat([0x92, 0xa4, 'N', 'o', 'd', 'e']), 0xdd, size - $out.len() - 11)
		}
		tree(filled($out, 0xc0, size)).is_err()
	},
)

# The value of an unknown field has the limit too: the map is a level, so 127 arrays read.
skipped : U64 -> List(U8)
skipped = |arrays| repeated([0x91], arrays, [0x00]).prepend('x').prepend(0xa1).prepend(0x82).concat([0xa1, 'n', 5])

expect one_field(skipped(127)) == Ok({ n: 5 })

expect one_field(skipped(128)) == Err(InvalidMsgPack(130))

expect sizes.all(|size| one_field(skipped(size)) == Err(InvalidMsgPack(130)))

# `array 16`, `map 16` and `map 32` are levels too, and so is a map with keys of two types.
in_field : List(U8) -> List(U8)
in_field = |value| [0x82, 0xa1, 'x'].concat(value).concat([0xa1, 'n', 5])

expect [[0xdc, 0, 1], [0xde, 0, 1, 0xa1, 'k'], [0xdf, 0, 0, 0, 1, 0xa1, 'k']].all(
	|unit|
		one_field(in_field(repeated(unit, 127, [0x00]))).is_ok()
			and one_field(in_field(repeated(unit, 128, [0x00]))).is_err(),
)

mixed_keys : U64 -> List(U8)
mixed_keys = |arrays| in_field(repeated([0x91], arrays, [0x00]).prepend(0x01).prepend(0x00).prepend('k').prepend(0xa1).prepend(0x82))

expect one_field(mixed_keys(126)).is_ok() and one_field(mixed_keys(127)).is_err()

# `parse_prefix` gives the first value and where it ends, with the same limit.
prefix : List(U8) -> Try({ value : Chain, rest : U64 }, MsgPack.Err)
prefix = |bytes| MsgPack.parse_prefix(bytes)

expect {
	bytes = chain_of(127)
	prefix(bytes.concat([0xc1])).map_ok(|r| r.rest) == Ok(bytes.len())
}

expect prefix(chain_of(128)) == Err(InvalidMsgPack(128 * 6))

# Many values next to each other are not nested.
expect flat_numbers(MsgPack.encode(List.repeat([[1.U8]], 1000))).is_ok()

flat_numbers : List(U8) -> Try(List(List(List(U8))), MsgPack.Err)
flat_numbers = |bytes| MsgPack.parse(bytes)

# ------------------------------------------------------------------ depth, declared-count form

Item : { a : U8, b : Try(U8, [Missing]) }

items : List(U8) -> Try(List(Item), MsgPack.Err)
items = |bytes| MsgPack.parse_declared_count(bytes)

# Each record declares two fields and has one. The next record is not inside it.
expect {
	list : List(Item)
	list = List.repeat({ a: 1, b: Err(Missing) }, 1000)
	items(MsgPack.encode_declared_count(list)) == Ok(list)
}

Optional : { b : Try(U8, [Missing]) }

optionals : List(U8) -> Try(List(Optional), MsgPack.Err)
optionals = |bytes| MsgPack.parse_declared_count(bytes)

absent : U64 -> List(Optional)
absent = |count| List.repeat({ b: Err(Missing) }, count)

# A record with no field written has no key that shows where it ends, so the check takes the
# records that follow it as inside it: a list of more than 127 of them is refused.
expect optionals(MsgPack.encode_declared_count(absent(127))) == Ok(absent(127))

expect optionals(MsgPack.encode_declared_count(absent(128))).is_err()

Tagged : [One(Item), Two(Item)]

tagged : List(U8) -> Try(List(Tagged), MsgPack.Err)
tagged = |bytes| MsgPack.parse_declared_count(bytes)

# The same with an array after each record.
expect {
	list : List(Tagged)
	list = List.repeat(One({ a: 1, b: Err(Missing) }), 1000)
	tagged(MsgPack.encode_declared_count(list)) == Ok(list)
}

# A dict has the count of its header, also with keys that are not `str`.
keyed : List(U8) -> Try(Nest, MsgPack.Err)
keyed = |bytes| MsgPack.parse_declared_count(bytes)

expect keyed(nest_of(1000)) == Err(InvalidMsgPack(64 * 8))

Named := [Named(Dict(Str, Named))].{
	is_eq : _
	encoder_for : _
	parser_for : _
}

named : List(U8) -> Try(Named, MsgPack.Err)
named = |bytes| MsgPack.parse_declared_count(bytes)

named_of : U64 -> List(U8)
named_of = |nodes| repeated([0x92, 0xa5, 'N', 'a', 'm', 'e', 'd', 0x81, 0xa1, 'k'], nodes - 1, [0x92, 0xa5, 'N', 'a', 'm', 'e', 'd', 0x80])

expect named(named_of(64)).is_ok()

expect named(named_of(1000)) == Err(InvalidMsgPack(64 * 10))

# ------------------------------------------------------------------ room from a header

start : List(U8) -> MsgPack
start = |bytes| MsgPack.{ bytes, declared: Bool.False }

top : MsgPack.State
top = { at: 0, left: 0, outer: [] }

# Whether the list and the dict at the start of `bytes` get room for their count at once.
counted_list : List(U8) -> Bool
counted_list = |bytes|
	match MsgPack.parse_list_start(start(bytes), top) {
		Ok(Counted(_)) => Bool.True
		_ => Bool.False
	}

counted_dict : List(U8) -> Bool
counted_dict = |bytes|
	match MsgPack.parse_dict_start(start(bytes), top) {
		Ok(Counted(_)) => Bool.True
		_ => Bool.False
	}

expect counted_list(filled([0xdc, 0, 16], 0xc0, 19)) and !counted_list(filled([0xdc, 0, 17], 0xc0, 20))

expect counted_dict(filled([0xde, 0, 16], 0xc0, 35)) and !counted_dict(filled([0xde, 0, 17], 0xc0, 37))

# ------------------------------------------------------------------ values about the limit

numbers : List(U8) -> Try(List(List(U16)), MsgPack.Err)
numbers = |bytes| MsgPack.parse(bytes)

# Lists of 0, 15, 16, 17 and 300 entries, and the same number of them.
expect [0, 15, 16, 17, 300].all(
	|count| {
		list = List.repeat(List.repeat(1000, count), count)
		numbers(MsgPack.encode(list)) == Ok(list)
	},
)

# Long lists and dicts next to each other and inside each other, in a record and a tuple.
Mixed : { lists : List((List(U8), Str)), dicts : Dict(U8, List(U8)), after : U8 }

mixed : List(U8) -> Try(Mixed, MsgPack.Err)
mixed = |bytes| MsgPack.parse(bytes)

indexes : List(U8)
indexes = List.repeat(0, 40).map_with_index(|_, i| i.to_u8_wrap())

expect {
	value : Mixed
	value = {
		lists: indexes.map(|i| (List.repeat(i, i.to_u64()), "s")),
		dicts: Dict.from_list(indexes.map(|i| (i, List.repeat(i, 40 - i.to_u64())))),
		after: 7,
	}
	mixed(MsgPack.encode(value)) == Ok(value)
}
