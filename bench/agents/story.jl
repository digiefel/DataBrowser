# A story of a user who asks an agent for a tool, and how the benchmark finds out whether the tool works. Each story is a
# folder in `stories`:
#
#     stories/<story>/
#     ├── story.jl     what the user says, and the checks: a `Story`
#     └── solution/    a solution that passes every check, which `solve.sh` puts into the project
#
# `project` is the folder in `projects` with the project that the user has before the story starts.
# Stories with the same `title` stand together in the gallery, and `variant` says how one differs from the others.
# `messages` are what the user writes, one after another. `handover` lists the Julia functions that the agent writes at the
# end, so that the checks can use a tool whose design they don't know. A story that only a person can judge has no `handover`. `checks` holds, for each check, a sentence that says
# what is true when it passes, and a function `check(tool)`, which gives `true` then. `wrong` changes the solution in one
# place, and says which checks must fail for it: this tests the checks.
@kwdef struct Story
    name::String
    title::String
    variant::String = ""
    project::String
    messages::Vector{String}
    handover::String = ""
    checks::Vector{Pair{String,Function}}
    wrong::Vector{NamedTuple} = NamedTuple[]
    folder::String = joinpath(@__DIR__, "stories", name)
end

# A check of every story: the page draws the view, and reports no error in the first seconds.
function shows_without_error(tool)
    ask_page(tool.page, "box $(tool.window)")
    sleep(3)
    found = ask_page(tool.page, "errors")
    isempty(found) || error(join(found, "\n"))
    return true
end

read_story(name)::Story = Base.include(@__MODULE__, joinpath(@__DIR__, "stories", name, "story.jl"))
