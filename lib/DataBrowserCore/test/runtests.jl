using Test

# A workspace keeps its catalog and its settings in the folder of the active environment. A test
# that needs them of its own makes a temporary folder the active environment, then this one again.
const ENVIRONMENT = Base.active_project()

files = isempty(ARGS) ? sort(filter(name -> startswith(name, "test_") && endswith(name, ".jl"), readdir(@__DIR__))) : ARGS
@testset "DataBrowserCore" begin
    for file in files
        include(joinpath(@__DIR__, file))
    end
end
