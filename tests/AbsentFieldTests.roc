import msgpack.MsgPack

## Records with absent `?:` and `Try(_, [Missing])` fields, and the declared-count form
## (`encode_declared_count`, `parse_declared_count`).
AbsentFieldTests :: [].{}

# ---------------------------------------------------------------- records with absent fields

Opt : { a : U8, z : Try(U8, [Missing]) }

Dflt : { a : U8, z ?: U8 }

Nest : { p : Opt, q : Dflt, z : U8 }

Wide : { f01 : U8, f02 : U8, f03 : U8, f04 : U8, f05 : U8, f06 : U8, f07 : U8, f08 : U8, f09 : U8, f10 : U8, f11 : U8, f12 : U8, f13 : U8, f14 : U8, f15 : U8, z : Try(U8, [Missing]) }

opt_enc : Opt -> List(U8)
opt_enc = |v| MsgPack.encode(v)

opt_back : Opt -> Bool
opt_back = |v| {
	r : Try(Opt, MsgPack.Err)
	r = MsgPack.parse(opt_enc(v))
	r == Ok(v)
}

dflt_enc : Dflt -> List(U8)
dflt_enc = |v| MsgPack.encode(v)

dflt_back : Dflt -> Bool
dflt_back = |v| {
	r : Try(Dflt, MsgPack.Err)
	r = MsgPack.parse(dflt_enc(v))
	r == Ok(v)
}

# An absent field is not in the header's count; a present one is.
expect opt_enc({ a: 1, z: Err(Missing) }) == [0x81, 0xa1, 0x61, 0x01]

expect opt_enc({ a: 1, z: Ok(2) }) == [0x82, 0xa1, 0x61, 0x01, 0xa1, 0x7a, 0x02]

expect dflt_enc({ a: 1 }) == [0x81, 0xa1, 0x61, 0x01]

expect dflt_enc({ a: 1, z: 2 }) == [0x82, 0xa1, 0x61, 0x01, 0xa1, 0x7a, 0x02]

expect opt_back({ a: 1, z: Err(Missing) }) and opt_back({ a: 1, z: Ok(2) }) and dflt_back({ a: 1 }) and dflt_back({ a: 1, z: 2 })

# Every field absent: an empty map.
expect {
	v : { z : Try(U8, [Missing]) }
	v = { z: Err(Missing) }
	r : Try({ z : Try(U8, [Missing]) }, MsgPack.Err)
	r = MsgPack.parse(MsgPack.encode(v))
	MsgPack.encode(v) == [0x80] and r == Ok(v)
}

# A record inside a record: each header counts its own fields only.
expect {
	v : Nest
	v = { p: { a: 1, z: Err(Missing) }, q: { a: 2 }, z: 3 }
	r : Try(Nest, MsgPack.Err)
	r = MsgPack.parse(MsgPack.encode(v))
	bytes = [0x83, 0xa1, 0x70, 0x81, 0xa1, 0x61, 0x01, 0xa1, 0x71, 0x81, 0xa1, 0x61, 0x02, 0xa1, 0x7a, 0x03]
	MsgPack.encode(v) == bytes and r == Ok(v)
}

expect {
	v : List(Opt)
	v = [{ a: 1, z: Err(Missing) }, { a: 2, z: Ok(3) }, { a: 4, z: Err(Missing) }]
	r : Try(List(Opt), MsgPack.Err)
	r = MsgPack.parse(MsgPack.encode(v))
	r == Ok(v)
}

# 16 fields or more have a `map 16` header.
expect {
	v : Wide
	v = { f01: 1, f02: 2, f03: 3, f04: 4, f05: 5, f06: 6, f07: 7, f08: 8, f09: 9, f10: 10, f11: 11, f12: 12, f13: 13, f14: 14, f15: 15, z: Err(Missing) }
	r : Try(Wide, MsgPack.Err)
	r = MsgPack.parse(MsgPack.encode(v))
	MsgPack.encode(v).sublist({ start: 0, len: 3 }) == [0xde, 0x00, 0x0f] and r == Ok(v)
}

expect {
	v : Wide
	v = { f01: 1, f02: 2, f03: 3, f04: 4, f05: 5, f06: 6, f07: 7, f08: 8, f09: 9, f10: 10, f11: 11, f12: 12, f13: 13, f14: 14, f15: 15, z: Ok(16) }
	MsgPack.encode(v).sublist({ start: 0, len: 3 }) == [0xde, 0x00, 0x10]
}

# The count carries into its high byte.
expect {
	out : Try(List(U8), [])
	out = MsgPack.encode_record(
		[],
		300,
		|start, field| {
			var $o = start
			for _ in 0.U64..<257 {
				$o = field($o, "", |s| Ok(s))?
			}
			Ok($o)
		},
	)
	match out {
		Ok(bytes) => bytes.sublist({ start: 0, len: 3 }) == [0xde, 0x01, 0x01]
	}
}

# ---------------------------------------------------------------- the declared-count form

# A writer of the declared-count form puts the declared field count in the map header, and only the present fields.
Two : { a : U8, y : Try(U8, [Missing]), z ?: U8 }

Mid : { a : Try(U8, [Missing]), b : U8, z : Try(U8, [Missing]) }

Pair : { p : Opt, w : Two, x : U8 }

Clash : { q : Dflt, z : U8 }

Twin : { q : Opt, z : Try(U8, [Missing]) }

expect {
	r : Try(Opt, MsgPack.Err)
	r = MsgPack.parse_declared_count([0x82, 0xa1, 0x61, 0x01])
	r == Ok({ a: 1, z: Err(Missing) })
}

expect {
	r : Try(Dflt, MsgPack.Err)
	r = MsgPack.parse_declared_count([0x82, 0xa1, 0x61, 0x01])
	r == Ok({ a: 1 })
}

expect {
	r : Try(Two, MsgPack.Err)
	r = MsgPack.parse_declared_count([0x83, 0xa1, 0x61, 0x01])
	r == Ok({ a: 1, y: Err(Missing) })
}

expect {
	r : Try(Mid, MsgPack.Err)
	r = MsgPack.parse_declared_count([0x83, 0xa1, 0x62, 0x01])
	r == Ok({ a: Err(Missing), b: 1, z: Err(Missing) })
}

# Every field absent, at the end of the bytes: the count is larger than the bytes left.
expect {
	r : Try({ e : { z : Try(U8, [Missing]) } }, MsgPack.Err)
	r = MsgPack.parse_declared_count([0x81, 0xa1, 0x65, 0x81])
	r == Ok({ e: { z: Err(Missing) } })
}

# Nested: the key of the parent (`w`, `x`) is not a field of the child, so it ends the child.
expect {
	r : Try(Pair, MsgPack.Err)
	r = MsgPack.parse_declared_count([0x83, 0xa1, 0x70, 0x82, 0xa1, 0x61, 0x01, 0xa1, 0x77, 0x83, 0xa1, 0x61, 0x02, 0xa1, 0x78, 0x03])
	r == Ok({ p: { a: 1, z: Err(Missing) }, w: { a: 2, y: Err(Missing) }, x: 3 })
}

# In a list: the next item starts with a map header, not a key.
expect {
	r : Try(List(Two), MsgPack.Err)
	r = MsgPack.parse_declared_count([0x93, 0x83, 0xa1, 0x61, 0x01, 0x83, 0xa1, 0x61, 0x02, 0xa1, 0x79, 0x05, 0xa1, 0x7a, 0x06, 0x83, 0xa1, 0x61, 0x03, 0xa1, 0x7a, 0x07])
	r == Ok([{ a: 1, y: Err(Missing) }, { a: 2, y: Ok(5), z: 6 }, { a: 3, y: Err(Missing), z: 7 }])
}

# 16 declared fields, 15 written: `map 16` with the count 16.
expect {
	var $b = [0xde, 0x00, 0x10]
	for n in 1.U8..<16 {
		$b = $b.concat([0xa3, 0x66, 0x30 + n // 10, 0x30 + n % 10, n])
	}
	r : Try(Wide, MsgPack.Err)
	r = MsgPack.parse_declared_count($b)
	r == Ok({ f01: 1, f02: 2, f03: 3, f04: 4, f05: 5, f06: 6, f07: 7, f08: 8, f09: 9, f10: 10, f11: 11, f12: 12, f13: 13, f14: 14, f15: 15, z: Err(Missing) })
}

# The declared-count form of a value: each header has the declared count.
expect {
	v : Opt
	v = { a: 1, z: Err(Missing) }
	w : List(Opt)
	w = [{ a: 1, z: Ok(2) }]
	MsgPack.encode_declared_count(v) == [0x82, 0xa1, 0x61, 0x01] and MsgPack.encode_declared_count(w) == [0x91, 0x82, 0xa1, 0x61, 0x01, 0xa1, 0x7a, 0x02]
}

# Not read: the absent `q.z` has the name of the next key of the parent. `q` reads it, so `z` is missing; the error is that of the strict read.
expect {
	r : Try(Clash, MsgPack.Err)
	r = MsgPack.parse_declared_count([0x82, 0xa1, 0x71, 0x82, 0xa1, 0x61, 0x02, 0xa1, 0x7a, 0x03])
	r == Err(InvalidMsgPack(10))
}

# Two declared-count readings of the same bytes (`q.z` or `z`): the child reads the key.
expect {
	r : Try(Twin, MsgPack.Err)
	r = MsgPack.parse_declared_count([0x82, 0xa1, 0x71, 0x82, 0xa1, 0x61, 0x02, 0xa1, 0x7a, 0x03])
	r == Ok({ q: { a: 2, z: Ok(3) }, z: Err(Missing) })
}

# Bytes that the declared-count writer cannot make stay errors: a header above the declared count.
expect {
	r : Try(Opt, MsgPack.Err)
	r = MsgPack.parse_declared_count([0x83, 0xa1, 0x61, 0x01])
	r == Err(InvalidMsgPack(4))
}

expect {
	r : Try(Opt, MsgPack.Err)
	r = MsgPack.parse_declared_count([0x83, 0xa1, 0x61, 0x01, 0xa1, 0x7a, 0x02])
	r == Err(InvalidMsgPack(7))
}

# A required field that is absent.
expect {
	r : Try({ a : U8, b : U8 }, MsgPack.Err)
	r = MsgPack.parse_declared_count([0x82, 0xa1, 0x61, 0x01])
	r == Err(InvalidMsgPack(4))
}

# Fields out of order under a header that counts more pairs than the bytes have.
expect {
	r : Try(Mid, MsgPack.Err)
	r = MsgPack.parse_declared_count([0x83, 0xa1, 0x7a, 0x01, 0xa1, 0x62, 0x02])
	r == Err(InvalidMsgPack(7))
}

# A key of the parent that is an earlier field of the child: the order is not that of the declared-count writer.
expect {
	r : Try({ q : Mid, a : Try(U8, [Missing]) }, MsgPack.Err)
	r = MsgPack.parse_declared_count([0x82, 0xa1, 0x71, 0x83, 0xa1, 0x7a, 0x01, 0xa1, 0x62, 0x02, 0xa1, 0x61, 0x03])
	r.is_err()
}

# A field that the type lacks is still skipped in valid bytes.
expect {
	r : Try(Opt, MsgPack.Err)
	r = MsgPack.parse_declared_count([0x82, 0xa1, 0x61, 0x01, 0xa1, 0x6b, 0x05])
	r == Ok({ a: 1, z: Err(Missing) })
}

# `parse` is strict: the declared-count form is not valid MessagePack.
expect {
	r : Try(Opt, MsgPack.Err)
	r = MsgPack.parse([0x82, 0xa1, 0x61, 0x01])
	r == Err(InvalidMsgPack(4))
}

# Valid MessagePack reads the same with both.
expect {
	v : Nest
	v = { p: { a: 1, z: Err(Missing) }, q: { a: 2 }, z: 3 }
	r : Try(Nest, MsgPack.Err)
	r = MsgPack.parse_declared_count(MsgPack.encode(v))
	r == Ok(v)
}
