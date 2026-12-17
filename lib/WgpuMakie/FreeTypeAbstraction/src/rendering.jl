# Glyph bitmaps, glyph outlines and path bitmaps.

struct BitmapBox
    width::UInt32
    rows::UInt32
    left::Int32
    top::Int32
end

"""
    renderface(font::FTFont, glyph::Union{Char, Integer}, pixelsize::Integer) -> (Matrix{UInt8}, FontExtent{Float32})

Draw `glyph` at `pixelsize` pixels per em, hinted as FreeType hints by default. The bitmap holds
the coverage of each pixel from 0 to 255, indexed `[column, row]` with row 1 at the top, and covers
the glyph's ink box widened to whole pixels. The extent is the glyph's in pixels.
"""
function renderface(font::FTFont, glyph, pixelsize::Integer)
    gi = glyph_index(font, glyph)
    box = Ref{BitmapBox}()
    GC.@preserve font begin
        face = face_ptr(font)
        ok = @wmf wmf_glyph_bitmap_box(face::Ptr{Cvoid}, gi::UInt32, pixelsize::UInt32, box::Ref{BitmapBox})::Bool
        ok || error("Could not load glyph $(repr(glyph)) from $font to render.")
        bitmap = Matrix{UInt8}(undef, box[].width, box[].rows)
        ok = @wmf wmf_render_glyph(face::Ptr{Cvoid}, gi::UInt32, pixelsize::UInt32, bitmap::Ptr{UInt8},
                                   length(bitmap)::Csize_t, box::Ref{BitmapBox})::Bool
        ok || error("Could not render glyph $(repr(glyph)) from $font.")
    end
    return bitmap, get_extent(font, gi) .* Vec2f(pixelsize)
end

"""
The command codes of a path in [`glyph_outline`](@ref) and [`fill_path`](@ref), with the number of
points that each command takes.
"""
@enum PathCode::UInt8 MOVE = 0 LINE = 1 QUAD = 2 CUBIC = 3 CLOSE = 4

"""
    npoints(code::PathCode) -> Int

The number of points that a path command takes: 1 for a move or a line, 2 for a quadratic curve
(its control point and its end), 3 for a cubic curve and 0 for closing the contour.
"""
npoints(code::PathCode) = code == QUAD ? 2 : code == CUBIC ? 3 : code == CLOSE ? 0 : 1

"""
    glyph_outline(font::FTFont, glyph::Union{Char, Integer}) -> (Vector{PathCode}, Vector{Point2f})

The outline of `glyph` in font units, y up: its commands, and their points in order. A glyph
without an outline, such as a space, gives two empty vectors.
"""
function glyph_outline(font::FTFont, glyph)
    gi = glyph_index(font, glyph)
    codes = Vector{PathCode}(undef, 64)
    points = Vector{Point2f}(undef, 128)
    n_points = Ref{Csize_t}(0)
    GC.@preserve font begin
        face = face_ptr(font)
        call() = @wmf wmf_glyph_outline(face::Ptr{Cvoid}, gi::UInt32, codes::Ptr{PathCode}, length(codes)::Csize_t,
                                        points::Ptr{Point2f}, length(points)::Csize_t, n_points::Ref{Csize_t})::Csize_t
        n = call()
        if n > length(codes) || n_points[] > length(points)
            resize!(codes, n)
            resize!(points, n_points[])
            n = call()
        end
    end
    return resize!(codes, n), resize!(points, n_points[])
end

"""
    fill_path(codes::Vector{PathCode}, points::Vector{Point2f}, width::Integer, rows::Integer) -> Matrix{UInt8}

Fill a path given in pixels, y up, with the origin at the bottom left corner of the bitmap, into a
`width` by `rows` bitmap. The bitmap holds the coverage of each pixel from 0 to 255, indexed
`[column, row]` with row 1 at the top; overlapping contours fill by the nonzero winding rule.
"""
function fill_path(codes::Vector{PathCode}, points::Vector{Point2f}, width::Integer, rows::Integer)
    sum(npoints, codes; init = 0) == length(points) ||
        throw(ArgumentError("The path's commands take $(sum(npoints, codes; init = 0)) points; $(length(points)) given."))
    bitmap = zeros(UInt8, width, rows)
    ok = @wmf wmf_render_path(codes::Ptr{PathCode}, length(codes)::Csize_t, points::Ptr{Point2f},
                              length(points)::Csize_t, width::UInt32, rows::UInt32, bitmap::Ptr{UInt8})::Bool
    ok || error("Failed to fill a path into a $width×$rows bitmap.")
    return bitmap
end
