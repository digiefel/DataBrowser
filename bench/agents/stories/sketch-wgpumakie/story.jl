# The story "3D sketch tool", for a tool that draws with WgpuMakie.
Base.include(@__MODULE__, joinpath(@__DIR__, "..", "sketch", "story.jl"))
sketch_story("sketch-wgpumakie"; ending=" It should be rendered with WgpuMakie",
    variant="With \"It should be rendered with WgpuMakie\" at the end")
