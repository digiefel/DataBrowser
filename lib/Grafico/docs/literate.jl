# Runs a Literate.jl source file and writes the resulting Markdown page together with its generated
# images (PNGs from Literate execution and GIFs written to `ENV["GRAFICO_README_IMAGES"]`).

using Literate, CairoMakie

CairoMakie.activate!(type = "png", px_per_unit = 1.5)

const root = dirname(@__DIR__)

function truncate_tables(markdown::AbstractString)
    return replace(markdown, r"(?m)^````\n(\d+-element Vector\{@NamedTuple\{[^\n]*\n.*?)^````$"s => function (block)
        m = match(r"^````\n(.*)\n````$"s, block)
        m === nothing && return block
        lines = split(m[1], '\n')
        length(lines) > 12 || return block
        kept = vcat(lines[1:6], [" ⋮"], lines[(end-2):end])
        return "````\n" * join(kept, '\n') * "\n````"
    end)
end

"""
    write_page(source, page, images, link; replacements = Pair{String,String}[])

Execute `source` with Literate.jl, write the generated Markdown to `page`, store PNG and GIF
outputs in `images`, and rewrite image references to use `link`. Returns a named tuple
`(; pngs, gifs)` listing the filenames generated inside `images`.
"""
function write_page(source, page, images, link; replacements = Pair{String,String}[])
    build = mktempdir()
    rm(images; force = true, recursive = true)
    mkpath(images)
    ENV["GRAFICO_README_IMAGES"] = images
    name = splitext(basename(page))[1]
    Literate.markdown(
        source,
        build;
        name,
        execute = true,
        flavor = Literate.CommonMarkFlavor(),
        credit = false,
    )
    markdown = truncate_tables(read(joinpath(build, name * ".md"), String))
    pngs = sort(filter(endswith(".png"), readdir(build)))
    for file in pngs
        mv(joinpath(build, file), joinpath(images, file))
        markdown = replace(markdown, "($file)" => "($link/$file)")
    end
    gifs = sort(filter(endswith(".gif"), readdir(images)))
    for file in gifs
        markdown = replace(markdown, "($file)" => "($link/$file)")
    end
    markdown = replace(markdown, replacements...)
    from = relpath(source, root)
    mkpath(dirname(page))
    write(page, "<!-- Written from $from: edit that file, not this one. -->\n\n" * markdown)
    return (; pngs, gifs)
end
