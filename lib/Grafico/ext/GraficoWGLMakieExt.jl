"""
Draws the pages that Grafico writes, such as a figure that `save` steps through, with WGLMakie's
three.js code. Each frame holds the values of WGLMakie's drawing objects.
"""
module GraficoWGLMakieExt

using Grafico, Makie, WGLMakie, Base64
import Bonito, Logging

include("recording/logger.jl")
include("recording/values.jl")
include("recording/capture.jl")

end
