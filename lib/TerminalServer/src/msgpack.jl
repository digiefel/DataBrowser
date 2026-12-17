# MessagePack, the binary form of JSON in which the runtime interface sends its maps. MsgPack.jl
# reads a map into a `Dict{Any,Any}`, and a trimmed program cannot call a function on a value of
# unknown type, so the server reads and writes the few kinds of value that its messages hold
# through `Value`, a type of its own.

"""
    Value

One MessagePack value: `nothing`, a boolean, an integer, a float, a text, bytes, a list or a map
with text keys. `kind` says which, and only the fields of that kind matter.
"""
struct Value
    kind::Symbol
    number::Int64
    float::Float64
    bytes::Vector{UInt8}
    items::Vector{Value}
    keys::Vector{String}
end

Value() = Value(:nil, 0, 0.0, UInt8[], Value[], String[])
Value(x::Bool) = Value(:bool, Int64(x), 0.0, UInt8[], Value[], String[])
Value(x::Integer) = Value(:int, Int64(x), 0.0, UInt8[], Value[], String[])
Value(x::AbstractString) = Value(:text, 0, 0.0, Vector{UInt8}(codeunits(x)), Value[], String[])
Value(x::Vector{UInt8}) = Value(:bytes, 0, 0.0, x, Value[], String[])
Value(x::Vector{Value}) = Value(:list, 0, 0.0, UInt8[], x, String[])
Value(x::Vector{String}) = Value(Value[Value(item) for item in x])
"""A map of the pairs `fields`, each a text key and a `Value`."""
map_value(fields::Vector{Pair{String,Value}}) = Value(:map, 0, 0.0, UInt8[], Value[last(field) for field in fields], String[first(field) for field in fields])
map_value(fields::Pair{String,Value}...) = map_value(Pair{String,Value}[fields...])

isnil(value::Value) = value.kind === :nil
text(value::Value)::String = value.kind === :text ? String(copy(value.bytes)) : ""
integer(value::Value, default::Int)::Int = value.kind === :int ? Int(value.number) : value.kind === :float ? round(Int, value.float) : default

"""
    field(value::Value, key::String) -> Value

The field `key` of the map `value`, or a nil value when there is none.
"""
function field(value::Value, key::String)::Value
    if value.kind === :map
        for (i, name) in enumerate(value.keys)
            name == key && return value.items[i]
        end
    end
    return Value()
end

# The `n` bytes after `position` as a big-endian number.
function big_endian(bytes::Vector{UInt8}, position::Int, n::Int)::UInt64
    number = UInt64(0)
    for i in position+1:position+n
        number = number << 8 | bytes[i]
    end
    return number
end

# The `n` bytes after `position` as a big-endian signed number.
function signed_big_endian(bytes::Vector{UInt8}, position::Int, n::Int)::Int64
    number = big_endian(bytes, position, n)
    shift = 64 - 8n
    return reinterpret(Int64, number << shift) >> shift
end

# The length that the `n` bytes after `position` give, or the short length in `tag` when `n` is 0.
size_at(bytes::Vector{UInt8}, position::Int, n::Int, tag::UInt8, mask::UInt8)::Int =
    n == 0 ? Int(tag & mask) : Int(big_endian(bytes, position, n))

# Read one value from `bytes` after `position`, and give it with the position of its last byte.
function unpack(bytes::Vector{UInt8}, position::Int)::Tuple{Value,Int}
    position += 1
    tag = bytes[position]
    tag <= 0x7f && return Value(tag), position
    tag >= 0xe0 && return Value(Int64(reinterpret(Int8, tag))), position
    tag == 0xc0 && return Value(), position
    tag == 0xc2 && return Value(false), position
    tag == 0xc3 && return Value(true), position
    if 0xcc <= tag <= 0xcf
        n = 1 << (tag - 0xcc)
        return Value(Int64(big_endian(bytes, position, n))), position + n
    elseif 0xd0 <= tag <= 0xd3
        n = 1 << (tag - 0xd0)
        return Value(signed_big_endian(bytes, position, n)), position + n
    elseif tag == 0xca
        return Value(:float, 0, Float64(reinterpret(Float32, UInt32(big_endian(bytes, position, 4)))), UInt8[], Value[], String[]), position + 4
    elseif tag == 0xcb
        return Value(:float, 0, reinterpret(Float64, big_endian(bytes, position, 8)), UInt8[], Value[], String[]), position + 8
    elseif 0xa0 <= tag <= 0xbf || 0xd9 <= tag <= 0xdb || 0xc4 <= tag <= 0xc6
        n = 0xa0 <= tag <= 0xbf ? 0 : tag in (0xd9, 0xc4) ? 1 : tag in (0xda, 0xc5) ? 2 : 4
        count = size_at(bytes, position, n, tag, 0x1f)
        position += n
        part = bytes[position+1:position+count]
        return Value(0xc4 <= tag <= 0xc6 ? :bytes : :text, 0, 0.0, part, Value[], String[]), position + count
    elseif 0x90 <= tag <= 0x9f || tag == 0xdc || tag == 0xdd
        n = tag <= 0x9f ? 0 : tag == 0xdc ? 2 : 4
        count = size_at(bytes, position, n, tag, 0x0f)
        position += n
        items = Vector{Value}(undef, count)
        for i in 1:count
            items[i], position = unpack(bytes, position)
        end
        return Value(items), position
    elseif 0x80 <= tag <= 0x8f || tag == 0xde || tag == 0xdf
        n = tag <= 0x8f ? 0 : tag == 0xde ? 2 : 4
        count = size_at(bytes, position, n, tag, 0x0f)
        position += n
        keys, items = Vector{String}(undef, count), Vector{Value}(undef, count)
        for i in 1:count
            key, position = unpack(bytes, position)
            keys[i] = text(key)
            items[i], position = unpack(bytes, position)
        end
        return Value(:map, 0, 0.0, UInt8[], items, keys), position
    end
    error("a MessagePack value of an unknown type")
end

"""
    unpack(bytes::Vector{UInt8}) -> Value

The MessagePack value that `bytes` holds.
"""
unpack(bytes::Vector{UInt8})::Value = first(unpack(bytes, 0))

# Write the length `n` of a text, bytes, a list or a map, with the tags of its sizes.
function write_length(io::IOBuffer, n::Int, short::UInt8, short_limit::Int, tags::NTuple{3,UInt8})
    if n < short_limit
        write(io, short | UInt8(n))
    elseif n <= typemax(UInt8) && tags[1] != 0x00
        write(io, tags[1], UInt8(n))
    elseif n <= typemax(UInt16)
        write(io, tags[2], hton(UInt16(n)))
    else
        write(io, tags[3], hton(UInt32(n)))
    end
end

"""
    pack(io::IOBuffer, value::Value)

Write `value` as MessagePack.
"""
function pack(io::IOBuffer, value::Value)
    kind = value.kind
    if kind === :nil
        write(io, 0xc0)
    elseif kind === :bool
        write(io, value.number == 0 ? 0xc2 : 0xc3)
    elseif kind === :int
        n = value.number
        if 0 <= n <= 0x7f
            write(io, UInt8(n))
        elseif -32 <= n < 0
            write(io, reinterpret(UInt8, Int8(n)))
        else
            write(io, 0xd3, hton(n))
        end
    elseif kind === :float
        write(io, 0xcb, hton(value.float))
    elseif kind === :text
        write_length(io, length(value.bytes), 0xa0, 32, (0xd9, 0xda, 0xdb))
        write(io, value.bytes)
    elseif kind === :bytes
        write_length(io, length(value.bytes), 0x00, 0, (0xc4, 0xc5, 0xc6))
        write(io, value.bytes)
    elseif kind === :list
        write_length(io, length(value.items), 0x90, 16, (0x00, 0xdc, 0xdd))
        for item in value.items
            pack(io, item)
        end
    else
        write_length(io, length(value.items), 0x80, 16, (0x00, 0xde, 0xdf))
        for (key, item) in zip(value.keys, value.items)
            pack(io, Value(key))
            pack(io, item)
        end
    end
    return nothing
end

pack(value::Value)::Vector{UInt8} = (io = IOBuffer(); pack(io, value); take!(io))
