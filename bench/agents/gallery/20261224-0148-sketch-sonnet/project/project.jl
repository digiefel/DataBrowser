# The sketch tool (view type `SketchView`, sketch.jl, page mods/sketch.html). It has no data sources.
using DataBrowser

include("sketch.jl")

project = define_project("Empty"; sources=[])
