"""
Fonts for Makie, measured and drawn by the Rust crate `wgpu-makie-fonts`, which the WgpuMakie viewer
also links, so Julia and the viewer measure and draw glyphs with the same code.

The package keeps the name, UUID and functions of the FreeTypeAbstraction package that wraps
FreeType, so Makie and MathTeXEngine use it unchanged. Its results follow FreeType: the same face
metrics, glyph metrics and glyph bitmap boxes. Glyph bitmaps differ only at curved edges, by the
quarter pixel within which the Rust crate flattens curves into lines.

The native library is `libwgpu_makie_fonts`, built with `cargo build --release -p wgpu-makie-fonts`
in `lib/WgpuMakie/crates`; the environment variable `WGPU_MAKIE_FONTS_LIB` can name another copy.
"""
module FreeTypeAbstraction

using GeometryBasics
using GeometryBasics: Vec, Vec2, Vec2f, Point2f, Rect2, Rect2f, widths
import Base: ==
import Base.Broadcast: BroadcastStyle, Style, broadcasted
using BaseDirs
import Mmap

include("library.jl")
include("types.jl")
include("rendering.jl")
include("findfonts.jl")
include("layout.jl")

export FTFont, FontExtent, renderface, findfont

const valid_fontpaths = String[]

"""
    fontpaths() -> Vector{String}

The folders that [`findfont`](@ref) searches: the system's font folders and their subfolders, and
the folder in the environment variable `FREETYPE_ABSTRACTION_FONT_PATH` when it is set.
"""
fontpaths() = valid_fontpaths

function __init__()
    find_library!()
    append!(valid_fontpaths, BaseDirs.fonts(existent = true))
    @static if Sys.isunix() && !Sys.isapple()
        i = firstindex(valid_fontpaths)
        while i <= length(valid_fontpaths)
            path = valid_fontpaths[i]
            isdir(path) && append!(valid_fontpaths, filter(isdir, readdir(path, join = true)))
            i += 1
        end
    end
    if haskey(ENV, "FREETYPE_ABSTRACTION_FONT_PATH")
        path = ENV["FREETYPE_ABSTRACTION_FONT_PATH"]
        isdir(path) || error("The environment variable FREETYPE_ABSTRACTION_FONT_PATH names no folder: $path")
        push!(valid_fontpaths, path)
    end
end

end # module
