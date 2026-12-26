"""
A 2D whiteboard that turns into a small 3D CAD tool. [`Sketch`](@ref) holds a drawing;
[`set_value!`](@ref), [`move_shapes!`](@ref), [`outputs`](@ref) and [`export_sketch`](@ref) use it from code.
"""
module Sketching
export Sketch, open_sketch, set_value!, move_shapes!, outputs, export_sketch, sketch_figure, evaluate
include("model.jl")
include("editor.jl")
end
