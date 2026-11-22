"""
    portable(value)

The value that a client reads in place of `value`. Any Julia value is a valid value of a
workspace: the [`data`](@ref) of an item, the result of a computation, or what a view writes.
`scan` of DataBrowserCore reads a part of a value, and the type of `portable(value)` decides the
*kind* of the value, which says what its parts are:

| `portable(value)` is | Kind | A part is |
|:---|:---|:---|
| a Tables.jl table, such as a `DataFrame` | `:table` | a range of rows, and columns by name |
| any other `AbstractArray` | `:array` | a range for each dimension |
| an `AbstractString` | `:text` | a range of bytes |
| an `AbstractVector{UInt8}` | `:bytes` | a range of bytes |
| a number, a symbol, a character, `nothing` or `missing` | `:scalar` | the value |
| anything else, such as a struct or a dictionary | `:structure` | a range of its fields, each again a value |

The default is `value` itself, so arrays, tables, strings, byte vectors and structs need no method.
Define a method for a type that reads better as another value. For example, a spectrum that
holds two vectors reads as a table of two columns:

```julia
struct Spectrum
    wavelength::Vector{Float64}
    counts::Vector{Float64}
end
DataBrowserAPI.portable(spectrum::Spectrum) = (; spectrum.wavelength, spectrum.counts)
```

A method returns a value that exists already, or one that takes little time to build, because
`scan` calls `portable` each time it reads a part. The representations of a value, which are what
`show` writes for a MIME type such as `text/plain` or `image/png`, come from `value` itself.

An item reads as a structure with the fields `data` and `metadata`.
"""
portable(value) = value
portable(item::AbstractDataItem) = (; data=data(item), metadata=metadata(item))
