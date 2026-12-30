## `MsgPack`: MessagePack (the public binary format, https://msgpack.org) on the compiler's
## codec protocol (`encoder_for`, `parser_for`), so every record, tuple, tag union, list, set,
## `Dict` and number gets it with no code, as with `Json`. The bytes are plain MessagePack, with
## no header or version byte: any MessagePack reader can read them.
##
## The reader's type gives the shape. Records and tags carry names, so values survive added,
## removed and reordered fields and tags.
##
## | Shape | Bytes |
## |---|---|
## | `U8` to `U64`, non-negative `I8` to `I64` | the shortest of positive fixint, `uint 8/16/32/64` |
## | negative `I8` to `I64` | the shortest of negative fixint, `int 8/16/32/64` (any width is read) |
## | `U128`, `I128`, `Dec` | `bin 8` of 16 little-endian bytes (`Dec` as its `I128` attos) |
## | `F32`, `F64` | `float 32`, `float 64` |
## | `Bool` | `true` (`0xC3`), `false` (`0xC2`) |
## | `Str` | `str` (fixstr, `str 8/16/32`), UTF-8 (checked on read) |
## | `List`, `Set`, tuple | `array` of the items (a tuple's length must match its type) |
## | record | `map` from field name (`Str`) to value. Any order is read; a field the type lacks is skipped by walking its bytes; a missing `?:` or `Try(_, [Missing])` field is absent; a missing required field is `MissingField` |
## | tag union | `array`: the tag name (`Str`), then its payloads |
## | `Dict` | `map`, each key by its own encoding |
##
## `MsgPack.encode(-1.I64)` is `[0xFF]`; `{ n: 5.U8 }` is `81 A1 6E 05`; `300.U16` is
## `CD 01 2C`; `Run(3.U64)` is `92 A3 52 75 6E 03`. A number is read at any width that holds it
## (a `U32` 5 sent as `uint 64` reads) and refused when it does not fit the type, so an `I64` or
## `U64` above 2^53 is exact. A count (array, map) larger than the bytes left is
## `InvalidMsgPack`, so a corrupt count cannot ask for memory the input does not hold. Trailing
## bytes are invalid. No version byte is written: give a value's version in its storage key.
##
## ```roc
## bytes = MsgPack.encode(laps)
## laps2 : Try(List(I64), _)
## laps2 = MsgPack.parse(bytes)
## ```
MsgPack := { bytes : List(U8), declared : Bool }.{

	## `InvalidMsgPack(at)`: the bytes are not a value of the type, `at` the byte position.
	## `MissingField`: a record field the type requires is absent (the protocol gives the hook
	## only the name, which the error does not keep: a `Str` here costs 2.4 KB at 15 types).
	Err : [InvalidMsgPack(U64), MissingField]

	## The position of the parser. `left` is the entries left in the innermost list or dict that
	## is read one at a time, and `outer` has that count of each such list or dict around it.
	State : { at : U64, left : U64, outer : List(U64) }

	## A list or dict of at most this many entries gets its room at once. A longer one grows as
	## it is read, so a header cannot reserve memory for entries that the bytes do not hold.
	max_counted : U64
	max_counted = 16

	## The most lists and maps nested in each other that a read takes. A record, a dict, a list, a
	## tuple and a tag are one each. A parser of a recursive type calls itself for each level, so
	## bytes that nest deeper could overflow the stack.
	max_depth : U64
	max_depth = 128

	a.Encodable(err) :
		where [
			a.encoder_for : MsgPack -> (a, List(U8) -> Try(List(U8), err)),
		]

	## A list or a map that `check_depth` is in: the values left in it, and for a map whether it
	## has a key that is a `str` and one that is not.
	Open : { left : U64, map : Bool, str_key : Bool, other_key : Bool }

	a.Parseable(errs) :
		where [
			a.parser_for : MsgPack -> (MsgPack.State -> Try({ value : a, rest : MsgPack.State }, errs)),
		]

	## The bytes of `value`. A value of any type with no function in it has an encoding, and
	## `MsgPack` never fails to write one.
	encode : a -> List(U8) where [a.Encodable([])]
	encode = |value| {
		Shape : a
		enc = Shape.encoder_for(MsgPack.{ bytes: [], declared: Bool.False })
		match enc(value, []) {
			Ok(out) => out
		}
	}

	## The value in `bytes`: one value of the type, then no more bytes.
	parse : List(U8) -> Try(a, MsgPack.Err) where [a.Parseable(MsgPack.Err)]
	parse = |bytes| read(bytes, Bool.False)

	## The value at the start of `bytes`, and the offset after it, for a caller that has more
	## bytes behind the value. It has the limits of `parse`. A caller that runs `parser_for`
	## itself does not get the depth limit.
	parse_prefix : List(U8) -> Try({ value : a, rest : U64 }, MsgPack.Err) where [a.Parseable(MsgPack.Err)]
	parse_prefix = |bytes| read_prefix(bytes, Bool.False)

	## The bytes of `value` in the declared-count form: each record's map header has the number
	## of fields that the type declares, also the absent `?:` and `Try(_, [Missing])` fields,
	## and only the present fields follow. This is not valid MessagePack when a field is absent;
	## some writers made it. Use it to make test data for `parse_declared_count`.
	encode_declared_count : a -> List(U8) where [a.Encodable([])]
	encode_declared_count = |value| {
		Shape : a
		enc = Shape.encoder_for(MsgPack.{ bytes: [], declared: Bool.True })
		# The first byte 0xC1 (never used in MessagePack) tells encode_record to write the declared count.
		match enc(value, [0xc1]) {
			Ok(out) => out.drop_first(1)
		}
	}

	## As `parse`, and also reads bytes in the declared-count form (`encode_declared_count`).
	## The strict read comes first, so valid MessagePack gives the same value as `parse`. Only
	## when it fails, a second read takes a record's map as ended at the end of the bytes, at a
	## key place that holds no `str`, or at a key that is not a field of the record. That value
	## is kept only if `encode_declared_count` writes exactly these bytes for it; else the error
	## is the strict read's.
	parse_declared_count : List(U8) -> Try(a, MsgPack.Err) where [a.Parseable(MsgPack.Err), a.Encodable([])]
	parse_declared_count = |bytes|
		match read(bytes, Bool.False) {
			Ok(v) => Ok(v)
			Err(e) =>
				match read(bytes, Bool.True) {
					Ok(v) => if (encode_declared_count(v) == bytes) Ok(v) else Err(e)
					Err(_) => Err(e)
				}
		}

	read : List(U8), Bool -> Try(a, MsgPack.Err) where [a.Parseable(MsgPack.Err)]
	read = |bytes, declared| {
		r = read_prefix(bytes, declared)?
		if (r.rest == bytes.len()) Ok(r.value) else Err(InvalidMsgPack(r.rest))
	}

	read_prefix : List(U8), Bool -> Try({ value : a, rest : U64 }, MsgPack.Err) where [a.Parseable(MsgPack.Err)]
	read_prefix = |bytes, declared| {
		check_depth(bytes, declared)?
		Shape : a
		p = Shape.parser_for(MsgPack.{ bytes, declared })
		r = p({ at: 0, left: 0, outer: [] })?
		Ok({ value: r.value, rest: r.rest.at })
	}

	## An error at the first list or map that is nested more than `max_depth` deep. The check
	## walks the bytes and not the type, so it also covers the values of unknown fields. It stops
	## at a byte that is not MessagePack, where the parser stops too.
	##
	## In the declared-count form (`declared`) a map can have fewer entries than its header
	## says. As the parser does for a record, the check ends a map at a key place that holds no
	## `str`, but only when the map has a `str` key and no other key, so that a dict with other
	## keys keeps its count. The check can count a level too many, and never one too few.
	check_depth : List(U8), Bool -> Try({}, MsgPack.Err)
	check_depth = |bytes, declared| {
		# A level takes at least one byte.
		if bytes.len() <= max_depth {
			return Ok({})
		}
		var $open = []
		var $at = 0
		while $at < bytes.len() {
			match $open.last() {
				Ok(frame) =>
					if frame.left == 0 {
						$open = $open.drop_last(1)
						if $open.is_empty() {
							return Ok({})
						}
					} else {
						key_place = frame.map and frame.left % 2 == 0
						b = bytes.get($at) ?? 0
						is_str = (b >= 0xa0 and b < 0xc0) or (b >= 0xd9 and b <= 0xdb)
						if declared and key_place and !is_str and frame.str_key and !frame.other_key {
							$open = $open.drop_last(1)
						} else {
							str_key = frame.str_key or (key_place and is_str)
							other_key = frame.other_key or (key_place and !is_str)
							$open = $open.set($open.len() - 1, { left: frame.left - 1, map: frame.map, str_key, other_key }) ?? $open
							match enter(bytes, $at, $open) {
								Ok(entered) => {
									$open = entered.open
									$at = entered.at
								}
								Err(TooDeep) => return Err(InvalidMsgPack($at))
								Err(NotMsgPack) => return Ok({})
							}
						}
					}
				# The root value.
				Err(_) =>
					match enter(bytes, $at, $open) {
						Ok(entered) => {
							if entered.open.is_empty() {
								return Ok({})
							}
							$open = entered.open
							$at = entered.at
						}
						Err(_) => return Ok({})
					}
			}
		}
		Ok({})
	}

	## The offset after the value that starts at `at`, or after its header for a list or a map,
	## which is then the last of `open`.
	enter : List(U8), U64, List(MsgPack.Open) -> Try({ at : U64, open : List(MsgPack.Open) }, [TooDeep, NotMsgPack])
	enter = |bytes, at, open| {
		b = bytes.get(at) ?? 0
		is_map = (b >= 0x80 and b < 0x90) or b == 0xde or b == 0xdf
		if is_map or (b >= 0x90 and b < 0xa0) or b == 0xdc or b == 0xdd {
			if open.len() >= max_depth {
				return Err(TooDeep)
			}
			header =
				if is_map {
					len_in(bytes, at, 0x80, 0x0f, 0, 0xde, 0xdf)
				} else {
					len_in(bytes, at, 0x90, 0x0f, 0, 0xdc, 0xdd)
				}
			match header {
				Ok(h) => {
					left = if (is_map) 2 * h.len else h.len
					Ok({ at: h.rest, open: open.append({ left, map: is_map, str_key: Bool.False, other_key: Bool.False }) })
				}
				Err(_) => Err(NotMsgPack)
			}
		} else {
			match skip_value(bytes, at) {
				Ok(next) => Ok({ at: next, open })
				Err(_) => Err(NotMsgPack)
			}
		}
	}

	rename_field : MsgPack, Str -> Str
	rename_field = |_, name| name

	missing_field : MsgPack, Str -> MsgPack.Err
	missing_field = |_, _name| MissingField

	invalid_value : MsgPack, U64 -> MsgPack.Err
	invalid_value = |_, at| InvalidMsgPack(at)

	# ---------------------------------------------------------------- bytes

	be_out : List(U8), U64, U64 -> List(U8)
	be_out = |out, n, width| {
		var $o = out
		var $i = width
		while $i > 0 {
			$i = $i - 1
			$o = $o.append(n.shr_zf_wrap(($i * 8).to_u8_wrap()).to_u8_wrap())
		}
		$o
	}

	be_in : List(U8), U64, U64 -> Try(U64, MsgPack.Err)
	be_in = |bytes, at, width| {
		if at + width > bytes.len() {
			return Err(InvalidMsgPack(at))
		}
		var $v = 0.U64
		for i in 0.U64..<width {
			b = bytes.get(at + i) ?? 0
			$v = $v.shl_wrap(8).bitwise_or(b.to_u64())
		}
		Ok($v)
	}

	byte_at : List(U8), U64 -> Try(U8, MsgPack.Err)
	byte_at = |bytes, at| bytes.get(at).map_err(|_| InvalidMsgPack(at))

	uint_out : List(U8), U64 -> List(U8)
	uint_out = |out, n|
		if n < 0x80 {
			out.append(n.to_u8_wrap())
		} else if n < 0x100 {
			out.append(0xcc).append(n.to_u8_wrap())
		} else if n < 0x10000 {
			be_out(out.append(0xcd), n, 2)
		} else if n < 0x100000000 {
			be_out(out.append(0xce), n, 4)
		} else {
			be_out(out.append(0xcf), n, 8)
		}

	sint_out : List(U8), I64 -> List(U8)
	sint_out = |out, n|
		if n >= 0 {
			uint_out(out, n.to_u64_wrap())
		} else if n >= -32 {
			out.append(n.to_u8_wrap())
		} else if n >= -128 {
			out.append(0xd0).append(n.to_u8_wrap())
		} else if n >= -32768 {
			be_out(out.append(0xd1), n.to_u64_wrap(), 2)
		} else if n >= -2147483648 {
			be_out(out.append(0xd2), n.to_u64_wrap(), 4)
		} else {
			be_out(out.append(0xd3), n.to_u64_wrap(), 8)
		}

	## Any msgpack integer: its value (an I64's bits when `neg`) and where it ends.
	int_in : List(U8), U64 -> Try({ value : U64, neg : Bool, rest : U64 }, MsgPack.Err)
	int_in = |bytes, at| {
		b = byte_at(bytes, at)?
		if b < 0x80 {
			Ok({ value: b.to_u64(), neg: Bool.False, rest: at + 1 })
		} else if b >= 0xe0 {
			Ok({ value: b.to_i8_wrap().to_i64().to_u64_wrap(), neg: Bool.True, rest: at + 1 })
		} else if b >= 0xcc and b <= 0xcf {
			w = (1.U64).shl_wrap((b - 0xcc))
			v = be_in(bytes, at + 1, w)?
			Ok({ value: v, neg: Bool.False, rest: at + 1 + w })
		} else if b >= 0xd0 and b <= 0xd3 {
			w = (1.U64).shl_wrap((b - 0xd0))
			raw = be_in(bytes, at + 1, w)?
			shift = (64 - w * 8).to_u8_wrap()
			v = raw.shl_wrap(shift).to_i64_wrap().shr_wrap(shift)
			Ok({ value: v.to_u64_wrap(), neg: v < 0, rest: at + 1 + w })
		} else {
			Err(InvalidMsgPack(at))
		}
	}

	unsigned_in : List(U8), U64, U64 -> Try({ value : U64, rest : U64 }, MsgPack.Err)
	unsigned_in = |bytes, at, max| {
		r = int_in(bytes, at)?
		if r.neg or r.value > max {
			return Err(InvalidMsgPack(at))
		}
		Ok({ value: r.value, rest: r.rest })
	}

	signed_in : List(U8), U64, I64, I64 -> Try({ value : I64, rest : U64 }, MsgPack.Err)
	signed_in = |bytes, at, min, max| {
		r = int_in(bytes, at)?
		if !r.neg and r.value > max.to_u64_wrap() {
			return Err(InvalidMsgPack(at))
		}
		v = r.value.to_i64_wrap()
		if v < min or v > max {
			return Err(InvalidMsgPack(at))
		}
		Ok({ value: v, rest: r.rest })
	}

	## A header with a count or length: fix range (`fix_lo`, 5 or 4 bits by `fix_mask`), then 1/2/4-byte forms at `b8`, `b16`, `b32` (0 when the form has none).
	len_in : List(U8), U64, U8, U8, U8, U8, U8 -> Try({ len : U64, rest : U64 }, MsgPack.Err)
	len_in = |bytes, at, fix_lo, fix_mask, b8, b16, b32| {
		b = byte_at(bytes, at)?
		if b >= fix_lo and b <= fix_lo + fix_mask {
			Ok({ len: (b - fix_lo).to_u64(), rest: at + 1 })
		} else if b8 != 0 and b == b8 {
			n = be_in(bytes, at + 1, 1)?
			Ok({ len: n, rest: at + 2 })
		} else if b == b16 {
			n = be_in(bytes, at + 1, 2)?
			Ok({ len: n, rest: at + 3 })
		} else if b == b32 {
			n = be_in(bytes, at + 1, 4)?
			Ok({ len: n, rest: at + 5 })
		} else {
			Err(InvalidMsgPack(at))
		}
	}

	len_out : List(U8), U64, U8, U8, U8, U8 -> List(U8)
	len_out = |out, n, fix_lo, b8, b16, b32|
		if n < 16 or (fix_lo == 0xa0 and n < 32) {
			out.append(fix_lo + n.to_u8_wrap())
		} else if b8 != 0 and n < 0x100 {
			out.append(b8).append(n.to_u8_wrap())
		} else if n < 0x10000 {
			be_out(out.append(b16), n, 2)
		} else {
			be_out(out.append(b32), n, 4)
		}

	## One more in the big-endian map count whose low byte is at `at`.
	count_field : List(U8), U64 -> List(U8)
	count_field = |out, at| {
		n = out.get(at) ?? 0
		o = out.set(at, if (n == 255) 0 else n + 1) ?? []
		if (n == 255) count_field(o, at - 1) else o
	}

	str_head_in : List(U8), U64 -> Try({ len : U64, rest : U64 }, MsgPack.Err)
	str_head_in = |bytes, at| {
		h = len_in(bytes, at, 0xa0, 0x1f, 0xd9, 0xda, 0xdb)?
		if h.len > bytes.len() - h.rest {
			return Err(InvalidMsgPack(h.rest))
		}
		Ok(h)
	}

	str_in : List(U8), U64 -> Try({ value : Str, rest : U64 }, MsgPack.Err)
	str_in = |bytes, at| {
		h = str_head_in(bytes, at)?
		text = Str.from_utf8(bytes.sublist({ start: h.rest, len: h.len })) ? |_| InvalidMsgPack(h.rest)
		Ok({ value: text, rest: h.rest + h.len })
	}

	str_out : List(U8), Str -> List(U8)
	str_out = |out, text| {
		b = text.to_utf8()
		len_out(out, b.len(), 0xa0, 0xd9, 0xda, 0xdb).concat(b)
	}

	array_in : List(U8), U64 -> Try({ len : U64, rest : U64 }, MsgPack.Err)
	array_in = |bytes, at| count_ok(bytes, len_in(bytes, at, 0x90, 0x0f, 0, 0xdc, 0xdd)?)

	map_in : List(U8), U64 -> Try({ len : U64, rest : U64 }, MsgPack.Err)
	map_in = |bytes, at| count_ok(bytes, len_in(bytes, at, 0x80, 0x0f, 0, 0xde, 0xdf)?)

	count_ok : List(U8), { len : U64, rest : U64 } -> Try({ len : U64, rest : U64 }, MsgPack.Err)
	count_ok = |bytes, h| if (h.len > bytes.len() - h.rest) Err(InvalidMsgPack(h.rest)) else Ok(h)

	## bin8 of 16 little-endian bytes: the 128-bit numbers and Dec.
	wide_out : List(U8), U128 -> List(U8)
	wide_out = |out, n| {
		var $o = out.append(0xc4).append(16)
		for i in 0.U64..<16 {
			$o = $o.append(n.shr_zf_wrap((i * 8).to_u8_wrap()).to_u8_wrap())
		}
		$o
	}

	wide_in : List(U8), U64 -> Try({ value : U128, rest : U64 }, MsgPack.Err)
	wide_in = |bytes, at| {
		if byte_at(bytes, at)? != 0xc4 or byte_at(bytes, at + 1)? != 16 or at + 18 > bytes.len() {
			return Err(InvalidMsgPack(at))
		}
		var $v = 0.U128
		for i in 0.U64..<16 {
			b = bytes.get(at + 2 + i) ?? 0
			$v = $v.bitwise_or(b.to_u128().shl_wrap((i * 8).to_u8_wrap()))
		}
		Ok({ value: $v, rest: at + 18 })
	}

	## Skip one value of any type (an unknown record field): a count of values still to skip, no recursion.
	skip_value : List(U8), U64 -> Try(U64, MsgPack.Err)
	skip_value = |bytes, start| {
		var $at = start
		var $left = 1.U64
		while $left > 0 {
			$left = $left - 1
			b = byte_at(bytes, $at)?
			if b < 0x80 or b >= 0xe0 or b == 0xc0 or b == 0xc2 or b == 0xc3 {
				$at = $at + 1
			} else if b < 0x90 {
				$left = $left + 2 * (b - 0x80).to_u64()
				$at = $at + 1
			} else if b < 0xa0 {
				$left = $left + (b - 0x90).to_u64()
				$at = $at + 1
			} else if b < 0xc0 {
				$at = $at + 1 + (b - 0xa0).to_u64()
			} else if b == 0xc4 or b == 0xd9 {
				$at = $at + 2 + be_in(bytes, $at + 1, 1)?
			} else if b == 0xc5 or b == 0xda {
				$at = $at + 3 + be_in(bytes, $at + 1, 2)?
			} else if b == 0xc6 or b == 0xdb {
				$at = $at + 5 + be_in(bytes, $at + 1, 4)?
			} else if b == 0xc7 {
				$at = $at + 3 + be_in(bytes, $at + 1, 1)?
			} else if b == 0xc8 {
				$at = $at + 4 + be_in(bytes, $at + 1, 2)?
			} else if b == 0xc9 {
				$at = $at + 6 + be_in(bytes, $at + 1, 4)?
			} else if b == 0xca or b == 0xce or b == 0xd2 {
				$at = $at + 5
			} else if b == 0xcb or b == 0xcf or b == 0xd3 {
				$at = $at + 9
			} else if b == 0xcc or b == 0xd0 {
				$at = $at + 2
			} else if b == 0xcd or b == 0xd1 {
				$at = $at + 3
			} else if b >= 0xd4 and b <= 0xd8 {
				$at = $at + 2 + (1.U64).shl_wrap((b - 0xd4))
			} else if b == 0xdc {
				$left = $left + be_in(bytes, $at + 1, 2)?
				$at = $at + 3
			} else if b == 0xdd {
				$left = $left + be_in(bytes, $at + 1, 4)?
				$at = $at + 5
			} else if b == 0xde {
				$left = $left + 2 * be_in(bytes, $at + 1, 2)?
				$at = $at + 3
			} else if b == 0xdf {
				$left = $left + 2 * be_in(bytes, $at + 1, 4)?
				$at = $at + 5
			} else {
				return Err(InvalidMsgPack($at))
			}
			if $at > bytes.len() or $left > bytes.len() {
				return Err(InvalidMsgPack(start))
			}
		}
		Ok($at)
	}

	# ---------------------------------------------------------------- parse

	parse_str : MsgPack, MsgPack.State -> Try({ value : Str, rest : MsgPack.State }, MsgPack.Err)
	parse_str = |e, s| moved(s, str_in(e.bytes, s.at))

	parse_bool : MsgPack, MsgPack.State -> Try({ value : Bool, rest : MsgPack.State }, MsgPack.Err)
	parse_bool = |e, s|
		moved(
			s,
			match e.bytes.get(s.at) {
				Ok(0xc2) => Ok({ value: Bool.False, rest: s.at + 1 })
				Ok(0xc3) => Ok({ value: Bool.True, rest: s.at + 1 })
				_ => Err(InvalidMsgPack(s.at))
			},
		)

	parse_u8 : MsgPack, MsgPack.State -> Try({ value : U8, rest : MsgPack.State }, MsgPack.Err)
	parse_u8 = |e, s| {
		at = s.at
		r = unsigned_in(e.bytes, at, 255)?
		moved(s, Ok({ value: r.value.to_u8_wrap(), rest: r.rest }))
	}

	parse_u16 : MsgPack, MsgPack.State -> Try({ value : U16, rest : MsgPack.State }, MsgPack.Err)
	parse_u16 = |e, s| {
		at = s.at
		r = unsigned_in(e.bytes, at, 65535)?
		moved(s, Ok({ value: r.value.to_u16_wrap(), rest: r.rest }))
	}

	parse_u32 : MsgPack, MsgPack.State -> Try({ value : U32, rest : MsgPack.State }, MsgPack.Err)
	parse_u32 = |e, s| {
		at = s.at
		r = unsigned_in(e.bytes, at, 4294967295)?
		moved(s, Ok({ value: r.value.to_u32_wrap(), rest: r.rest }))
	}

	parse_u64 : MsgPack, MsgPack.State -> Try({ value : U64, rest : MsgPack.State }, MsgPack.Err)
	parse_u64 = |e, s| moved(s, unsigned_in(e.bytes, s.at, 18446744073709551615))

	parse_i8 : MsgPack, MsgPack.State -> Try({ value : I8, rest : MsgPack.State }, MsgPack.Err)
	parse_i8 = |e, s| {
		at = s.at
		r = signed_in(e.bytes, at, -128, 127)?
		moved(s, Ok({ value: r.value.to_i8_wrap(), rest: r.rest }))
	}

	parse_i16 : MsgPack, MsgPack.State -> Try({ value : I16, rest : MsgPack.State }, MsgPack.Err)
	parse_i16 = |e, s| {
		at = s.at
		r = signed_in(e.bytes, at, -32768, 32767)?
		moved(s, Ok({ value: r.value.to_i16_wrap(), rest: r.rest }))
	}

	parse_i32 : MsgPack, MsgPack.State -> Try({ value : I32, rest : MsgPack.State }, MsgPack.Err)
	parse_i32 = |e, s| {
		at = s.at
		r = signed_in(e.bytes, at, -2147483648, 2147483647)?
		moved(s, Ok({ value: r.value.to_i32_wrap(), rest: r.rest }))
	}

	parse_i64 : MsgPack, MsgPack.State -> Try({ value : I64, rest : MsgPack.State }, MsgPack.Err)
	parse_i64 = |e, s| moved(s, signed_in(e.bytes, s.at, I64.lowest, I64.highest))

	parse_u128 : MsgPack, MsgPack.State -> Try({ value : U128, rest : MsgPack.State }, MsgPack.Err)
	parse_u128 = |e, s| moved(s, wide_in(e.bytes, s.at))

	parse_i128 : MsgPack, MsgPack.State -> Try({ value : I128, rest : MsgPack.State }, MsgPack.Err)
	parse_i128 = |e, s| {
		at = s.at
		r = wide_in(e.bytes, at)?
		moved(s, Ok({ value: r.value.to_i128_wrap(), rest: r.rest }))
	}

	parse_dec : MsgPack, MsgPack.State -> Try({ value : Dec, rest : MsgPack.State }, MsgPack.Err)
	parse_dec = |e, s| {
		at = s.at
		r = wide_in(e.bytes, at)?
		moved(s, Ok({ value: Dec.from_attos(r.value.to_i128_wrap()), rest: r.rest }))
	}

	parse_f32 : MsgPack, MsgPack.State -> Try({ value : F32, rest : MsgPack.State }, MsgPack.Err)
	parse_f32 = |e, s| {
		at = s.at
		if byte_at(e.bytes, at)? != 0xca {
			return Err(InvalidMsgPack(at))
		}
		v = be_in(e.bytes, at + 1, 4)?
		moved(s, Ok({ value: F32.from_bits(v.to_u32_wrap()), rest: at + 5 }))
	}

	parse_f64 : MsgPack, MsgPack.State -> Try({ value : F64, rest : MsgPack.State }, MsgPack.Err)
	parse_f64 = |e, s| {
		at = s.at
		if byte_at(e.bytes, at)? != 0xcb {
			return Err(InvalidMsgPack(at))
		}
		v = be_in(e.bytes, at + 1, 8)?
		moved(s, Ok({ value: F64.from_bits(v), rest: at + 9 }))
	}

	parse_list_start : MsgPack, MsgPack.State -> Try([Counted({ len : U64, rest : MsgPack.State }), Uncounted(MsgPack.State)], MsgPack.Err)
	parse_list_start = |e, s| Ok(container(s, array_in(e.bytes, s.at)?))

	parse_list_next : MsgPack, MsgPack.State -> Try([Item(MsgPack.State), Done(MsgPack.State)], MsgPack.Err)
	parse_list_next = |_, s|
		match next_entry(s) {
			Ok(rest) => Ok(Item(rest))
			Err(rest) => Ok(Done(rest))
		}

	parse_list_after_item : MsgPack, MsgPack.State -> Try([Continue(MsgPack.State), Done(MsgPack.State)], MsgPack.Err)
	parse_list_after_item = |_, s| Ok(Continue(s))

	parse_tuple_start : MsgPack, MsgPack.State, U64 -> Try(MsgPack.State, MsgPack.Err)
	parse_tuple_start = |e, s, count| {
		h = array_in(e.bytes, s.at)?
		if (h.len == count) Ok({ ..s, at: h.rest }) else Err(InvalidMsgPack(s.at))
	}

	parse_tuple_next : MsgPack, MsgPack.State, U64, U64 -> Try(MsgPack.State, MsgPack.Err)
	parse_tuple_next = |_, s, _, _| Ok(s)

	parse_tuple_end : MsgPack, MsgPack.State, U64 -> Try(MsgPack.State, MsgPack.Err)
	parse_tuple_end = |_, s, _| Ok(s)

	parse_record_start : MsgPack, MsgPack.State -> Try([Counted({ len : U64, rest : MsgPack.State }), Uncounted(MsgPack.State)], MsgPack.Err)
	parse_record_start = |e, s| {
		# A declared-count header can count absent fields, so it is not bound by the bytes left.
		h = if (e.declared) len_in(e.bytes, s.at, 0x80, 0x0f, 0, 0xde, 0xdf)? else map_in(e.bytes, s.at)?
		Ok(Counted({ len: h.len, rest: { ..s, at: h.rest } }))
	}

	parse_record_field : MsgPack,
	Encoding.FieldName.FieldNames(_shape),
	MsgPack.State -> Try(
		[
			Field({ field : Encoding.FieldName(_shape), rest : MsgPack.State }),
			TryField({ name : Str, rest : MsgPack.State }),
			TryFieldCaseless({ name : Str, rest : MsgPack.State }),
			Continue(MsgPack.State),
			Done(MsgPack.State),
		],
		MsgPack.Err,
	)
	parse_record_field = |e, names, s| {
		at = s.at
		h = match str_head_in(e.bytes, at) {
			Ok(head) => head
			# Declared count: the bytes end, or the next item or value starts, before the header's count.
			Err(err) => return if (e.declared) Ok(Done(s)) else Err(err)
		}
		key = e.bytes.sublist({ start: h.rest, len: h.len })
		after = h.rest + h.len
		var $found = Err(NotFound)
		for f in names.iter() {
			if f.name().count_utf8_bytes() == h.len and f.name().to_utf8() == key {
				$found = Ok(f)
				break
			}
		}
		match $found {
			Ok(f) => Ok(Field({ field: f, rest: { ..s, at: after } }))
			# Declared count: a key that is not a field of this record is the next key of the parent.
			Err(_) => if (e.declared) Ok(Done(s)) else Ok(Continue({ ..s, at: skip_value(e.bytes, after)? }))
		}
	}

	parse_record_after_field : MsgPack, MsgPack.State -> Try([Continue(MsgPack.State), Done(MsgPack.State)], MsgPack.Err)
	parse_record_after_field = |_, s| Ok(Continue(s))

	skip_record_field : MsgPack, MsgPack.State -> Try(MsgPack.State, MsgPack.Err)
	skip_record_field = |e, s| Ok({ ..s, at: skip_value(e.bytes, s.at)? })

	parse_dict_start : MsgPack, MsgPack.State -> Try([Counted({ len : U64, rest : MsgPack.State }), Uncounted(MsgPack.State)], MsgPack.Err)
	parse_dict_start = |e, s| Ok(container(s, map_in(e.bytes, s.at)?))

	parse_dict_next : MsgPack, MsgPack.State -> Try([Entry(MsgPack.State), Done(MsgPack.State)], MsgPack.Err)
	parse_dict_next = |_, s|
		match next_entry(s) {
			Ok(rest) => Ok(Entry(rest))
			Err(rest) => Ok(Done(rest))
		}

	parse_dict_after_key : MsgPack, MsgPack.State -> Try(MsgPack.State, MsgPack.Err)
	parse_dict_after_key = |_, s| Ok(s)

	parse_dict_after_entry : MsgPack, MsgPack.State -> Try([Continue(MsgPack.State), Done(MsgPack.State)], MsgPack.Err)
	parse_dict_after_entry = |_, s| Ok(Continue(s))

	## The state after the header `h` of a list or dict.
	container : MsgPack.State, { len : U64, rest : U64 } -> [Counted({ len : U64, rest : MsgPack.State }), Uncounted(MsgPack.State)]
	container = |s, h|
		if h.len <= max_counted {
			Counted({ len: h.len, rest: { ..s, at: h.rest } })
		} else {
			Uncounted({ at: h.rest, left: h.len, outer: s.outer.append(s.left) })
		}

	## `Ok` with one entry fewer left in the innermost open list, `Err` without that list.
	next_entry : MsgPack.State -> Try(MsgPack.State, MsgPack.State)
	next_entry = |{ at, left, outer }|
		if left == 0 {
			Err({ at, left: outer.last() ?? 0, outer: outer.drop_last(1) })
		} else {
			Ok({ at, left: left - 1, outer })
		}

	moved : MsgPack.State, Try({ value : a, rest : U64 }, MsgPack.Err) -> Try({ value : a, rest : MsgPack.State }, MsgPack.Err)
	moved = |s, result|
		match result {
			Ok(r) => Ok({ value: r.value, rest: { ..s, at: r.rest } })
			Err(e) => Err(e)
		}

	parse_tag_union : MsgPack, Encoding.ParseTagUnionSpec(a, MsgPack, MsgPack.State, MsgPack.Err), MsgPack.State -> Try({ value : a, rest : MsgPack.State }, MsgPack.Err)
	parse_tag_union = |encoding, spec, s| {
		at = s.at
		h = array_in(encoding.bytes, at)?
		name = str_in(encoding.bytes, h.rest)?
		Encoding.ParseTagUnionSpec.parse(
			spec,
			{
				tag: name.value,
				encoding,
				state: { ..s, at: name.rest },
				start_payloads: |st, count| if (count + 1 == h.len) Ok(st) else Err(InvalidMsgPack(at)),
				next_payload: |st, _, _| Ok(st),
				finish_payloads: |st, _| Ok(st),
				missing: InvalidMsgPack(at),
			},
		)
	}

	parse_key_str : MsgPack, MsgPack.State -> Try({ value : Str, rest : MsgPack.State }, MsgPack.Err)
	parse_key_str = |encoding, s| MsgPack.parse_str(encoding, s)

	parse_key_bool : MsgPack, MsgPack.State -> Try({ value : Bool, rest : MsgPack.State }, MsgPack.Err)
	parse_key_bool = |encoding, s| MsgPack.parse_bool(encoding, s)

	parse_key_u8 : MsgPack, MsgPack.State -> Try({ value : U8, rest : MsgPack.State }, MsgPack.Err)
	parse_key_u8 = |encoding, s| MsgPack.parse_u8(encoding, s)

	parse_key_i8 : MsgPack, MsgPack.State -> Try({ value : I8, rest : MsgPack.State }, MsgPack.Err)
	parse_key_i8 = |encoding, s| MsgPack.parse_i8(encoding, s)

	parse_key_u16 : MsgPack, MsgPack.State -> Try({ value : U16, rest : MsgPack.State }, MsgPack.Err)
	parse_key_u16 = |encoding, s| MsgPack.parse_u16(encoding, s)

	parse_key_i16 : MsgPack, MsgPack.State -> Try({ value : I16, rest : MsgPack.State }, MsgPack.Err)
	parse_key_i16 = |encoding, s| MsgPack.parse_i16(encoding, s)

	parse_key_u32 : MsgPack, MsgPack.State -> Try({ value : U32, rest : MsgPack.State }, MsgPack.Err)
	parse_key_u32 = |encoding, s| MsgPack.parse_u32(encoding, s)

	parse_key_i32 : MsgPack, MsgPack.State -> Try({ value : I32, rest : MsgPack.State }, MsgPack.Err)
	parse_key_i32 = |encoding, s| MsgPack.parse_i32(encoding, s)

	parse_key_u64 : MsgPack, MsgPack.State -> Try({ value : U64, rest : MsgPack.State }, MsgPack.Err)
	parse_key_u64 = |encoding, s| MsgPack.parse_u64(encoding, s)

	parse_key_i64 : MsgPack, MsgPack.State -> Try({ value : I64, rest : MsgPack.State }, MsgPack.Err)
	parse_key_i64 = |encoding, s| MsgPack.parse_i64(encoding, s)

	parse_key_u128 : MsgPack, MsgPack.State -> Try({ value : U128, rest : MsgPack.State }, MsgPack.Err)
	parse_key_u128 = |encoding, s| MsgPack.parse_u128(encoding, s)

	parse_key_i128 : MsgPack, MsgPack.State -> Try({ value : I128, rest : MsgPack.State }, MsgPack.Err)
	parse_key_i128 = |encoding, s| MsgPack.parse_i128(encoding, s)

	parse_key_dec : MsgPack, MsgPack.State -> Try({ value : Dec, rest : MsgPack.State }, MsgPack.Err)
	parse_key_dec = |encoding, s| MsgPack.parse_dec(encoding, s)

	parse_key_f32 : MsgPack, MsgPack.State -> Try({ value : F32, rest : MsgPack.State }, MsgPack.Err)
	parse_key_f32 = |encoding, s| MsgPack.parse_f32(encoding, s)

	parse_key_f64 : MsgPack, MsgPack.State -> Try({ value : F64, rest : MsgPack.State }, MsgPack.Err)
	parse_key_f64 = |encoding, s| MsgPack.parse_f64(encoding, s)

	# ---------------------------------------------------------------- encode

	encode_str : Str, List(U8) -> Try(List(U8), _never_fails)
	encode_str = |text, out| Ok(str_out(out, text))

	encode_bool : Bool, List(U8) -> Try(List(U8), _never_fails)
	encode_bool = |b, out| Ok(out.append(if (b) 0xc3 else 0xc2))

	encode_u8 : U8, List(U8) -> Try(List(U8), _never_fails)
	encode_u8 = |n, out| Ok(uint_out(out, n.to_u64()))

	encode_u16 : U16, List(U8) -> Try(List(U8), _never_fails)
	encode_u16 = |n, out| Ok(uint_out(out, n.to_u64()))

	encode_u32 : U32, List(U8) -> Try(List(U8), _never_fails)
	encode_u32 = |n, out| Ok(uint_out(out, n.to_u64()))

	encode_u64 : U64, List(U8) -> Try(List(U8), _never_fails)
	encode_u64 = |n, out| Ok(uint_out(out, n))

	encode_i8 : I8, List(U8) -> Try(List(U8), _never_fails)
	encode_i8 = |n, out| Ok(sint_out(out, n.to_i64()))

	encode_i16 : I16, List(U8) -> Try(List(U8), _never_fails)
	encode_i16 = |n, out| Ok(sint_out(out, n.to_i64()))

	encode_i32 : I32, List(U8) -> Try(List(U8), _never_fails)
	encode_i32 = |n, out| Ok(sint_out(out, n.to_i64()))

	encode_i64 : I64, List(U8) -> Try(List(U8), _never_fails)
	encode_i64 = |n, out| Ok(sint_out(out, n))

	encode_u128 : U128, List(U8) -> Try(List(U8), _never_fails)
	encode_u128 = |n, out| Ok(wide_out(out, n))

	encode_i128 : I128, List(U8) -> Try(List(U8), _never_fails)
	encode_i128 = |n, out| Ok(wide_out(out, n.to_u128_wrap()))

	encode_dec : Dec, List(U8) -> Try(List(U8), _never_fails)
	encode_dec = |n, out| Ok(wide_out(out, n.to_attos().to_u128_wrap()))

	encode_f32 : F32, List(U8) -> Try(List(U8), _never_fails)
	encode_f32 = |n, out| Ok(be_out(out.append(0xca), n.to_bits().to_u64(), 4))

	encode_f64 : F64, List(U8) -> Try(List(U8), _never_fails)
	encode_f64 = |n, out| Ok(be_out(out.append(0xcb), n.to_bits(), 8))

	encode_list : List(U8), U64, (List(U8), (List(U8), (List(U8) -> Try(List(U8), err)) -> Try(List(U8), err)) -> Try(List(U8), err)) -> Try(List(U8), err)
	encode_list = |out, count, write_items| write_items(len_out(out, count, 0x90, 0, 0xdc, 0xdd), |acc, write_item| write_item(acc))

	encode_tuple : List(U8), U64, (List(U8), (List(U8), (List(U8) -> Try(List(U8), err)) -> Try(List(U8), err)) -> Try(List(U8), err)) -> Try(List(U8), err)
	encode_tuple = |out, count, write_items| write_items(len_out(out, count, 0x90, 0, 0xdc, 0xdd), |acc, write_item| write_item(acc))

	encode_record : List(U8), U64, (List(U8), (List(U8), Str, (List(U8) -> Try(List(U8), err)) -> Try(List(U8), err)) -> Try(List(U8), err)) -> Try(List(U8), err)
	encode_record = |out, count, write_fields| {
		if out.first() == Ok(0xc1) {
			# encode_declared_count: the header has the declared count.
			return write_fields(len_out(out, count, 0x80, 0, 0xde, 0xdf), |acc, name, write_value| write_value(str_out(acc, name)))
		}
		# `count` also has the absent `?:` and `Try(_, [Missing])` fields, so the header starts at 0 and each written field adds one.
		head = if (count < 16) out.append(0x80) else out.append(0xde).append(0).append(0)
		last = head.len() - 1
		write_fields(head, |acc, name, write_value| write_value(str_out(count_field(acc, last), name)))
	}

	encode_tag : List(U8), Str, U64, (List(U8), (List(U8), (List(U8) -> Try(List(U8), err)) -> Try(List(U8), err)) -> Try(List(U8), err)) -> Try(List(U8), err)
	encode_tag = |out, tag, count, write_payloads| write_payloads(str_out(len_out(out, count + 1, 0x90, 0, 0xdc, 0xdd), tag), |acc, write_item| write_item(acc))

	encode_dict : List(U8), U64, (List(U8), (List(U8), (List(U8) -> Try(List(U8), err)), (List(U8) -> Try(List(U8), err)) -> Try(List(U8), err)) -> Try(List(U8), err)) -> Try(List(U8), err)
	encode_dict = |out, count, write_entries|
		write_entries(
			len_out(out, count, 0x80, 0, 0xde, 0xdf),
			|acc, write_key, write_value| {
				k = write_key(acc)?
				write_value(k)
			},
		)

	encode_key_str : MsgPack, Str, List(U8) -> Try(List(U8), _never_fails)
	encode_key_str = |_, key, out| MsgPack.encode_str(key, out)

	encode_key_bool : MsgPack, Bool, List(U8) -> Try(List(U8), _never_fails)
	encode_key_bool = |_, key, out| MsgPack.encode_bool(key, out)

	encode_key_u8 : MsgPack, U8, List(U8) -> Try(List(U8), _never_fails)
	encode_key_u8 = |_, key, out| MsgPack.encode_u8(key, out)

	encode_key_i8 : MsgPack, I8, List(U8) -> Try(List(U8), _never_fails)
	encode_key_i8 = |_, key, out| MsgPack.encode_i8(key, out)

	encode_key_u16 : MsgPack, U16, List(U8) -> Try(List(U8), _never_fails)
	encode_key_u16 = |_, key, out| MsgPack.encode_u16(key, out)

	encode_key_i16 : MsgPack, I16, List(U8) -> Try(List(U8), _never_fails)
	encode_key_i16 = |_, key, out| MsgPack.encode_i16(key, out)

	encode_key_u32 : MsgPack, U32, List(U8) -> Try(List(U8), _never_fails)
	encode_key_u32 = |_, key, out| MsgPack.encode_u32(key, out)

	encode_key_i32 : MsgPack, I32, List(U8) -> Try(List(U8), _never_fails)
	encode_key_i32 = |_, key, out| MsgPack.encode_i32(key, out)

	encode_key_u64 : MsgPack, U64, List(U8) -> Try(List(U8), _never_fails)
	encode_key_u64 = |_, key, out| MsgPack.encode_u64(key, out)

	encode_key_i64 : MsgPack, I64, List(U8) -> Try(List(U8), _never_fails)
	encode_key_i64 = |_, key, out| MsgPack.encode_i64(key, out)

	encode_key_u128 : MsgPack, U128, List(U8) -> Try(List(U8), _never_fails)
	encode_key_u128 = |_, key, out| MsgPack.encode_u128(key, out)

	encode_key_i128 : MsgPack, I128, List(U8) -> Try(List(U8), _never_fails)
	encode_key_i128 = |_, key, out| MsgPack.encode_i128(key, out)

	encode_key_dec : MsgPack, Dec, List(U8) -> Try(List(U8), _never_fails)
	encode_key_dec = |_, key, out| MsgPack.encode_dec(key, out)

	encode_key_f32 : MsgPack, F32, List(U8) -> Try(List(U8), _never_fails)
	encode_key_f32 = |_, key, out| MsgPack.encode_f32(key, out)

	encode_key_f64 : MsgPack, F64, List(U8) -> Try(List(U8), _never_fails)
	encode_key_f64 = |_, key, out| MsgPack.encode_f64(key, out)

}
