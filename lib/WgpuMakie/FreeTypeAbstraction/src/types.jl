# Fonts, glyph metrics and font extents. `FontExtent` and its functions come from FreeTypeAbstraction
# (MIT license, see LICENSE.md).

"""
    FontExtent{T}

The metrics of one glyph, with the conventions of FreeType's glyph metrics
(freetype.org/freetype2/docs/glyphs/glyphs-3.html): `horizontal_bearing` goes from the origin to
the top left corner of the ink box, `advance` from this glyph's origin to the next one's, and
`scale` is the width and height of the ink box. [`get_extent`](@ref) gives them in ems.
"""
struct FontExtent{T}
    vertical_bearing::Vec{2, T}
    horizontal_bearing::Vec{2, T}
    advance::Vec{2, T}
    scale::Vec{2, T}
end

hadvance(ext::FontExtent) = ext.advance[1]
vadvance(ext::FontExtent) = ext.advance[2]
inkwidth(ext::FontExtent) = ext.scale[1]
inkheight(ext::FontExtent) = ext.scale[2]
hbearing_ori_to_left(ext::FontExtent) = ext.horizontal_bearing[1]
hbearing_ori_to_top(ext::FontExtent) = ext.horizontal_bearing[2]
leftinkbound(ext::FontExtent) = hbearing_ori_to_left(ext)
rightinkbound(ext::FontExtent) = leftinkbound(ext) + inkwidth(ext)
bottominkbound(ext::FontExtent) = hbearing_ori_to_top(ext) - inkheight(ext)
topinkbound(ext::FontExtent) = hbearing_ori_to_top(ext)

BroadcastStyle(::Type{<:FontExtent}) = Style{FontExtent}()
BroadcastStyle(::Style{FontExtent}, x) = Style{FontExtent}()
BroadcastStyle(x, ::Style{FontExtent}) = Style{FontExtent}()

function broadcasted(op, f::FontExtent, scaling::Vec)
    return FontExtent(
        op.(f.vertical_bearing, scaling[1]),
        op.(f.horizontal_bearing, scaling[2]),
        op.(f.advance, scaling),
        op.(f.scale, scaling),
    )
end

function broadcasted(op, f::FontExtent)
    return FontExtent(op.(f.vertical_bearing), op.(f.horizontal_bearing), op.(f.advance), op.(f.scale))
end

function broadcasted(op, ::Type{T}, f::FontExtent) where {T}
    return FontExtent(
        map(x -> op(T, x), f.vertical_bearing),
        map(x -> op(T, x), f.horizontal_bearing),
        map(x -> op(T, x), f.advance),
        map(x -> op(T, x), f.scale),
    )
end

function ==(x::FontExtent, y::FontExtent)
    return x.vertical_bearing == y.vertical_bearing && x.horizontal_bearing == y.horizontal_bearing &&
           x.advance == y.advance && x.scale == y.scale
end

"""
    bearing(extent::FontExtent) -> Vec2

The distance from the origin to the bottom left corner of the ink box.
"""
function bearing(extent::FontExtent{T}) where {T}
    return Vec2{T}(hbearing_ori_to_left(extent), hbearing_ori_to_top(extent) - inkheight(extent))
end

"""
    boundingbox(extent::FontExtent) -> Rect2

The ink box of a glyph, relative to its origin.
"""
boundingbox(extent::FontExtent{T}) where {T} = Rect2(bearing(extent), Vec2{T}(extent.scale))

# The metrics of a face and of a glyph, as `libwgpu_makie_fonts` writes them.
struct FaceMetrics
    units_per_em::UInt16
    ascender::Int16
    descender::Int16
    height::Int16
    num_glyphs::UInt32
end

struct GlyphMetrics
    width::Int32
    height::Int32
    hori_bearing_x::Int32
    hori_bearing_y::Int32
    hori_advance::Int32
    vert_bearing_x::Int32
    vert_bearing_y::Int32
    vert_advance::Int32
end

"""
    FTFont(path::AbstractString, use_cache::Bool = true)

One face of a font file: the first face of the file at `path`, read in place from a memory map.
With `use_cache`, the font keeps the extent of each glyph that [`get_extent`](@ref) measures.

Its properties are the face's `family_name`, `style_name`, and, in font units, `units_per_EM`,
`ascender`, `descender` and `height`, the distance between two baselines; `num_glyphs` is the number
of glyphs. Fonts are safe to use from several tasks at once.
"""
mutable struct FTFont
    face::Ptr{Cvoid}
    use_cache::Bool
    extent_cache::Dict{UInt64, FontExtent{Float32}}
    # Held while reading or filling `extent_cache`.
    lock::ReentrantLock
    # The bytes of the font file, which the face reads in place.
    mmapped::Vector{UInt8}
    metrics::FaceMetrics
    family_name::String
    style_name::String
    fontname::String

    function FTFont(data::Vector{UInt8}, index::Integer = 0, use_cache::Bool = true)
        face = GC.@preserve data @wmf wmf_font_open(pointer(data)::Ptr{UInt8}, length(data)::Csize_t, index::UInt32)::Ptr{Cvoid}
        face == C_NULL && error("The data holds no font face $index")
        metrics = Ref{FaceMetrics}()
        @wmf wmf_face_metrics(face::Ptr{Cvoid}, metrics::Ref{FaceMetrics})::Cvoid
        family, style = face_name(face, 0), face_name(face, 1)
        font = new(face, use_cache, Dict{UInt64, FontExtent{Float32}}(), ReentrantLock(), data,
                   metrics[], family, style, "$family $style")
        finalizer(close_face, font)
        return font
    end
end

function FTFont(path::AbstractString, use_cache::Bool = true)
    data = open(Mmap.mmap, path)
    try
        return FTFont(data, 0, use_cache)
    catch
        error("Couldn't load font \"$path\"")
    end
end

function close_face(font::FTFont)
    face = getfield(font, :face)
    face == C_NULL && return
    setfield!(font, :face, C_NULL)
    @wmf wmf_font_close(face::Ptr{Cvoid})::Cvoid
    return
end

function face_name(face::Ptr{Cvoid}, which::Integer)
    buf = Vector{UInt8}(undef, 128)
    n = @wmf wmf_face_name(face::Ptr{Cvoid}, which::UInt32, buf::Ptr{UInt8}, length(buf)::Csize_t)::Csize_t
    if n > length(buf)
        resize!(buf, n)
        @wmf wmf_face_name(face::Ptr{Cvoid}, which::UInt32, buf::Ptr{UInt8}, length(buf)::Csize_t)::Csize_t
    end
    return String(resize!(buf, n))
end

const FACE_PROPERTIES = (:family_name, :style_name, :units_per_EM, :ascender, :descender, :height, :num_glyphs)

Base.propertynames(::FTFont) = (FACE_PROPERTIES..., :fontname, :use_cache, :lock, :mmapped)

function Base.getproperty(font::FTFont, name::Symbol)
    m = getfield(font, :metrics)
    name === :units_per_EM && return m.units_per_em
    name === :ascender && return m.ascender
    name === :descender && return m.descender
    name === :height && return m.height
    name === :num_glyphs && return m.num_glyphs
    return getfield(font, name)
end

# The face, for the library's functions; it fails once the font is closed.
function face_ptr(font::FTFont)
    face = getfield(font, :face)
    face == C_NULL && error("$font is closed")
    return face
end

Base.show(io::IO, font::FTFont) = print(io, "FTFont (family = $(font.family_name), style = $(font.style_name))")

Base.Broadcast.broadcastable(ft::FTFont) = Ref(ft)

"""
    glyph_index(font::FTFont, glyph::Union{Char, Integer}) -> UInt64

The glyph that `font` draws for the character `glyph`, 0 when it has none. An integer is taken as
a glyph index already.
"""
function glyph_index(font::FTFont, char::Char)::UInt64
    GC.@preserve font @wmf wmf_glyph_index(face_ptr(font)::Ptr{Cvoid}, UInt32(char)::UInt32)::UInt32
end
glyph_index(::FTFont, int::Integer) = UInt64(int)

"""
    get_extent(font::FTFont, glyph::Union{Char, Integer}) -> FontExtent{Float32}

The metrics of `glyph` in ems: its metrics in font units divided by the face's units per em.
"""
function get_extent(font::FTFont, glyphspec)
    gi = glyph_index(font, glyphspec)
    getfield(font, :use_cache) || return internal_get_extent(font, gi)
    return @lock getfield(font, :lock) get!(() -> internal_get_extent(font, gi), getfield(font, :extent_cache), gi)
end

function internal_get_extent(font::FTFont, glyphspec)
    gi = glyph_index(font, glyphspec)
    m = Ref{GlyphMetrics}()
    ok = GC.@preserve font @wmf wmf_glyph_metrics(face_ptr(font)::Ptr{Cvoid}, gi::UInt32, m::Ref{GlyphMetrics})::Bool
    ok || error("Could not load glyph $(repr(glyphspec)) from $font to get extent.")
    return FontExtent(m[], Float32(font.units_per_EM))
end

function FontExtent(m::GlyphMetrics, scale::T) where {T <: AbstractFloat}
    return FontExtent(
        Vec{2, T}(m.vert_bearing_x, m.vert_bearing_y) ./ scale,
        Vec{2, T}(m.hori_bearing_x, m.hori_bearing_y) ./ scale,
        Vec{2, T}(m.hori_advance, m.vert_advance) ./ scale,
        Vec{2, T}(m.width, m.height) ./ scale,
    )
end

"""
    ascender(font::FTFont) -> Float64

The distance from the baseline to the top of a line, in ems.
"""
ascender(font) = font.ascender / font.units_per_EM

"""
    descender(font::FTFont) -> Float64

The distance from the baseline to the bottom of a line, in ems, negative below the baseline.
"""
descender(font) = font.descender / font.units_per_EM
