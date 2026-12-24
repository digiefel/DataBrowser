# A story of a user who asks an agent for a tool, and how the benchmark finds out whether the tool works. Each story is a
# folder in `stories`:
#
#     stories/<story>/
#     ├── story.jl     what the user says, and the checks: a `Story`
#     ├── project/     the project that the user has before
#     └── solution/    a solution that passes every check, which `solve.sh` puts into the project
#
# `messages` are what the user writes, one after another. `handover` lists the Julia functions that the agent writes at the
# end, so that the checks can use a tool whose design they don't know. `checks` holds, for each check, a sentence that says
# what is true when it passes, and a function `check(tool)`, which gives `true` then. `wrong` changes the solution in one
# place, and says which checks must fail for it: this tests the checks.
@kwdef struct Story
    name::String
    messages::Vector{String}
    handover::String
    checks::Vector{Pair{String,Function}}
    wrong::Vector{NamedTuple}
    folder::String = joinpath(@__DIR__, "stories", name)
end

read_story(name)::Story = Base.include(@__MODULE__, joinpath(@__DIR__, "stories", name, "story.jl"))
