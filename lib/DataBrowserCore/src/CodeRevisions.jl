"""
The revision of the code that a computation runs: a content hash of the code on its path, the
methods, types and constants that it can reach from its roots. The roots of a computation are the
methods, functions and types that it starts from, which the workspace gives.

Two definitions with the same source give the same revision, also in a new session, so running a
script again changes nothing, and the cache can keep a revision from one session to the next.

The revision reads the code without running it. It follows method by method the code that can
change during a session: `Main`, and the packages that an environment of the load path develops
from a local folder (`Pkg.develop`) or is itself. The code of any other package changes only with
its version: a package that the computation reaches counts by its entry in the Manifest, and so do
the packages that it depends on. Base and the standard library count by the Julia version.

A method counts when the computation can call it, as far as its code tells. The computation must
reach the function of the method, or, for a method that adds to a function of a package that the
revision does not follow, such as `Base.show`, that package or one that depends on it, whose code
may call the method. Besides, each argument of the method must take a value that the computation
can reach: a value that its code makes, takes or holds, or that the fields of such a value hold. So
`Base.show(io::IO, v::Volt)` counts for the computations that reach values of the type `Volt`, and
`Makie.plot!(p::MyPlot)` for those that also reach Makie. A method of a library function for
library types only, such as `Base.:+(::Vector, ::String)`, counts for every computation. The
revision lists in `untracked` the code that it cannot follow. See
`research_notes/code-change-detection/design.md`.
"""
module CodeRevisions

using SHA: sha1, SHA1_CTX, update!, digest!
import TOML

export CodeRevision, code_revision, code_age, Tuned, tune!

"""
The hash of the code a computation can reach, and the reasons some of that code may change unseen.
`parts` gives the hash of each method, type and value, to tell what changed. `objects` tells the live objects that the
code reads from others (see [`add_definition!`](@ref)), and `redefined` counts how often this session replaced one.
"""
struct CodeRevision
    hash::String
    parts::Vector{Pair{String,String}}
    untracked::Vector{String}
    objects::UInt
    redefined::Int
    ## The constants in this code that the user is tuning.
    tuned::Vector{Any}
end
CodeRevision(parts::Vector, untracked::Vector, objects::UInt, redefined::Int, tuned::Vector) =
    CodeRevision(bytes2hex(sha1(join(last.(parts), '\n'))), parts, untracked, objects, redefined, tuned)

"""
    Tuned(value)

A constant that the user is tuning, as `9` in `width = 9` while a slider moves. The function that holds it is compiled once
with this object in place of the constant, and reads the value with `tuned[]`. So [`tune!`](@ref) changes what the function
does without compiling it again:

```text
    function draw(data)                       function draw(data)
        width = 9              ──▶                width = tuned[]       tune!(tuned, 11), then tune!(tuned, 13), ...
        ...                                       ...
    end                                       end
```

The code revision counts its present value, and [`code_age`](@ref) says when to ask for the revision again.
"""
mutable struct Tuned{T}
    @atomic value::T
end
Base.getindex(tuned::Tuned) = @atomic tuned.value
part(tuned::Tuned) = "constant $(objectid(tuned))" => repr(tuned[])

"""
    tune!(tuned, value)

Give the constant `tuned` another value of its type. The results of the functions that read it are stale after this.
"""
function tune!(tuned::Tuned, value)::Nothing
    @atomic tuned.value = value
    Threads.atomic_add!(TUNES, 1)
    return nothing
end
const TUNES = Threads.Atomic{Int}(0)

"""
    code_age() -> UInt

A number that grows with each new method in Julia and each call of [`tune!`](@ref). While it stays the same, so does every code revision.
"""
code_age()::UInt = Base.get_world_counter() + TUNES[]

# ---------------------------------------------------------------------------
# Which modules can change
# ---------------------------------------------------------------------------

# Answers per module, kept for the session, as Julia keeps each module until it exits.
const CHANGEABLE = IdDict{Module,Bool}()
const LOCK = ReentrantLock()

"""
Whether code in `mod` can change during a session: `Main` and the modules made in it, and the
packages that an environment of the load path develops from a local folder (`Pkg.develop`), or that
an environment is itself. Packages that are in no environment, such as the one VS Code loads into
the session, count as libraries.
"""
function changeable(mod::Module)::Bool
    return @lock LOCK get!(CHANGEABLE, mod) do
        root = Base.moduleroot(mod)
        (root === Base || root === Core) && return false
        root === Main && return true
        package = get(packages(), Base.PkgId(root).uuid, nothing)
        return package !== nothing && package.changeable
    end
end

"""
A package of the environments of the load path: the text of its entry in the Manifest, which
stands for its code when the walk does not follow it, the packages that it depends on, and whether
its code can change during a session.
"""
struct Package
    name::String
    text::String
    deps::Vector{Base.UUID}
    changeable::Bool
end

# Read once per session: the packages change only between sessions.
const PACKAGES = Ref{Union{Nothing,Dict{Base.UUID,Package}}}(nothing)

"""
Whether the code of the package of the Manifest entry `entry` can change during a session: the
entry has a `path`, as a package added with `Pkg.develop` has, outside the `packages` folder of every
depot. Pkg also gives a `path` to each package that lives inside the repository of another package
that it installed, such as the packages in `lib` of DataBrowser itself; that code never changes.
"""
function editable(manifest::String, entry::AbstractDict)::Bool
    haskey(entry, "path") || return false
    path = abspath(dirname(manifest), entry["path"])
    installed = (abspath(depot, "packages") * Base.Filesystem.path_separator for depot in DEPOT_PATH)
    return !any(folder -> startswith(path, folder), installed)
end

"""The packages of the environments of the load path by their uuid, each from the first environment that has it."""
function packages()::Dict{Base.UUID,Package}
    known = @lock LOCK PACKAGES[]
    known === nothing || return known
    found = Dict{Base.UUID,Package}()
    for environment in Base.load_path()
        project = Base.env_project_file(environment)
        project isa String || continue
        own = TOML.parsefile(project)
        haskey(own, "uuid") && get!(found, Base.UUID(own["uuid"]), Package(get(own, "name", ""), "", [], true))
        manifest = Base.project_file_manifest_path(project)
        manifest === nothing && continue
        entries = get(TOML.parsefile(manifest), "deps", Dict())
        ## A dependency is named, or named with its uuid when two packages have its name.
        uuid(name) = Base.UUID(only(entries[name])["uuid"])
        for (name, list) in entries, entry in list
            deps = get(entry, "deps", String[])
            text = join((name, entry["uuid"], (get(entry, key, "") for key in ("version", "git-tree-sha1", "repo-url", "repo-rev"))...), ' ')
            get!(found, Base.UUID(entry["uuid"]), Package(name, text,
                deps isa AbstractDict ? Base.UUID.(collect(values(deps))) : uuid.(deps), editable(manifest, entry)))
        end
    end
    @lock LOCK PACKAGES[] = found
    return found
end

# ---------------------------------------------------------------------------
# One method: its text and what it refers to
# ---------------------------------------------------------------------------

"""
The content of one method: its name, a hash of its lowered code, the globals and values it refers
to, and the types of its arguments.
"""
struct MethodContent
    name::String
    hash::String
    names::Vector{Any}
    declared::Vector{Any}
    untracked::Vector{String}
end

# A redefinition makes a new `Method`, so the content of a `Method` stays valid for the session.
const CONTENTS = IdDict{Method,MethodContent}()

# Generated names of closures and keyword bodies contain '#' and a counter that depends on the order
# of definitions; their content is hashed where they are reached.
normal(name::Symbol)::String = occursin('#', String(name)) ? "#gen" : String(name)
normal(@nospecialize(type))::String =
    replace(string(type), r"var\"#[^\"]*\"" => "#gen", r"#[\w#]+" => "#gen")

"""Calls whose target the code computes at run time: the revision cannot follow them."""
const DYNAMIC = Dict(
    GlobalRef(Core, :eval) => "eval", GlobalRef(Base, :eval) => "eval",
    GlobalRef(Base, :invokelatest) => "invokelatest", GlobalRef(Base, :include) => "include",
    GlobalRef(Base, :getglobal) => "getglobal", GlobalRef(Core, :getglobal) => "getglobal")

function content(method::Method)::MethodContent
    known = @lock LOCK get(CONTENTS, method, nothing)
    known === nothing || return known
    io = IOBuffer()
    names = Any[]
    untracked = String[]
    print(io, normal(method.sig), '\n')
    ## The function of the method is left out when it is a singleton: following it would follow
    ## its other methods too, such as the `process` of every other type. A closure that captures
    ## values, or a callable object, keeps its type, whose fields hold what it captured.
    parameters = Base.unwrap_unionall(method.sig).parameters
    own = parameters[1] isa Type && parameters[1] <: Function && Base.issingletontype(parameters[1])
    own || push!(names, parameters[1])
    declared = collect(Any, parameters[2:end])
    isdefined(method, :generator) && push!(untracked, "$(method.name) is a generated function")
    code = try
        Base.uncompressed_ast(method).code
    catch
        nothing
    end
    if code === nothing
        print(io, "<no source>")
    else
        for statement in code
            write_statement!(io, names, untracked, code, statement)
            print(io, '\n')
        end
    end
    ## The code of a function `f` with keywords is in a second method, of a function named like `#f#12`, which gets the keywords and
    ## then the same arguments. So it counts whenever this one does, also if the walk reached no value for an argument, as for a root
    ## whose caller gives them.
    bodies = filter(name -> name isa GlobalRef && startswith(String(name.name), "#$(method.name)#") && isdefined(name.mod, name.name), names)
    foreach(body -> append!(names, methods(getglobal(body.mod, body.name))), bodies)
    name = string(method.module, '.', normal(method.name), ' ', normal(method.sig))
    found = MethodContent(name, bytes2hex(sha1(take!(io))), names, declared, untracked)
    @lock LOCK CONTENTS[method] = found
    return found
end

"""Write one lowered statement without slot names or line numbers, and collect what it refers to."""
function write_statement!(io::IO, names::Vector{Any}, untracked::Vector{String}, code, @nospecialize(x))
    if x isa Expr
        callee = isempty(x.args) ? nothing : x.args[1]
        if x.head === :call && callee isa GlobalRef && haskey(DYNAMIC, callee) &&
                !(callee.name === :getglobal && length(x.args) == 3 && literal(x.args[3]))
            push!(untracked, "it calls `$(DYNAMIC[callee])`")
        end
        ## `Module.name` lowers to `getproperty(Module, :name)`: it refers to `Module.name`.
        if x.head === :call && length(x.args) == 3 && x.args[1] == GlobalRef(Base, :getproperty) &&
                x.args[3] isa QuoteNode && x.args[3].value isa Symbol
            owner = x.args[2] isa Core.SSAValue ? code[x.args[2].id] : x.args[2]
            owner = owner isa GlobalRef && isdefined(owner.mod, owner.name) ? getglobal(owner.mod, owner.name) : owner
            owner isa Module && push!(names, GlobalRef(owner, x.args[3].value))
        end
        print(io, '(', x.head)
        for arg in x.args
            print(io, ' ')
            write_statement!(io, names, untracked, code, arg)
        end
        print(io, ')')
    elseif x isa Tuned
        ## Its value can change while the content of the method stays, so it is a part of its own.
        print(io, "constant")
        push!(names, x)
    elseif x isa GlobalRef
        print(io, nameof(x.mod), '.', normal(x.name))
        push!(names, x)
    elseif x isa Core.SSAValue
        print(io, '%', x.id)
    elseif x isa Core.SlotNumber
        print(io, '_', x.id)
    elseif x isa Core.Argument
        print(io, '_', x.n)
    elseif x isa Core.ReturnNode
        print(io, "return ")
        isdefined(x, :val) && write_statement!(io, names, untracked, code, x.val)
    elseif x isa Core.GotoNode
        print(io, "goto ", x.label)
    elseif x isa Core.GotoIfNot
        print(io, "gotoifnot ")
        write_statement!(io, names, untracked, code, x.cond)
        print(io, ' ', x.dest)
    elseif x isa QuoteNode
        print(io, "quote ")
        write_statement!(io, names, untracked, code, x.value)
    elseif x isa Function || x isa Type
        print(io, normal(x isa Type ? x : typeof(x)))
        push!(names, x)
    elseif x isa Core.NewvarNode
        print(io, "newvar ", x.slot.id)
    else
        print(io, string(typeof(x), ':', sprint(show, x; context=:limit => true)))
        ## A value in the code, such as one that a macro put there, can reach methods of its type.
        push!(names, typeof(x))
    end
end

literal(@nospecialize(x))::Bool = x isa QuoteNode || x isa Symbol

# ---------------------------------------------------------------------------
# Methods of libraries, and the packages that stand for them
# ---------------------------------------------------------------------------

# The methods that changeable modules add to functions of libraries, each with its library, for one
# world age.
const EXTENSIONS = Ref{Pair{UInt,Vector{Tuple{Module,Method}}}}(UInt(0) => [])

# The types of functions that no computation of the project calls, such as those that choose a view for a part of the code. Many of their methods take
# values of a library, so each new one would make every computation run again.
const LEFT_OUT = Base.Lockable(Set{DataType}())
"""
    leave_out!(functions...)

Let a new method of one of `functions` leave the results of the project current. A package calls this in its `__init__` for the functions that extend the
workspace itself, and that the code of a project never calls.
"""
leave_out!(functions::Function...) = (@lock LEFT_OUT foreach(f -> push!(LEFT_OUT[], typeof(f)), functions); nothing)

"""
The methods that changeable modules add to functions of libraries, such as `Base.show` for a
project type, each with its library. The code of the library, and of the packages that depend on
it, may call any of them (see [`callable`](@ref)).
"""
function extensions(world::UInt)::Vector{Tuple{Module,Method}}
    known = @lock LOCK EXTENSIONS[]
    first(known) == world && return last(known)
    found = Tuple{Module,Method}[]
    left_out = @lock LEFT_OUT copy(LEFT_OUT[])
    Base.visit(Core.methodtable) do method
        changeable(method.module) || return
        owner = library(method)
        ## A keyword method has the function as its third parameter.
        (owner === nothing || any(in(left_out), first(Base.unwrap_unionall(method.sig).parameters, 3))) && return
        ## A replaced method stays in the table; keep only the methods of this world.
        live = Base._methods_by_ftype(method.sig, -1, world)
        live !== nothing && any(match -> match.method === method, live) && push!(found, (owner, method))
    end
    @lock LOCK EXTENSIONS[] = world => found
    return found
end

"""
The library whose function `method` adds to, or whose type it constructs, or `nothing` when the
function or the type belongs to a changeable module.
"""
function library(method::Method)::Union{Nothing,Module}
    parameters = Base.unwrap_unionall(method.sig).parameters
    F = parameters[1]
    ## A keyword method belongs to the function after `kwcall`.
    if F === typeof(Core.kwcall) && length(parameters) >= 3
        F = parameters[3]
    end
    ## A constructor belongs to the module of its type.
    if F isa DataType && F <: Type && F.parameters[1] isa Type
        T = Base.unwrap_unionall(F.parameters[1])
        T isa DataType && return changeable(parentmodule(T)) ? nothing : Base.moduleroot(parentmodule(T))
    end
    owner = F isa DataType ? parentmodule(F) : Main
    return changeable(owner) ? nothing : Base.moduleroot(owner)
end

"""The packages of the modules `libraries`, and the packages that they depend on."""
function dependencies(libraries::Set{Module})::Set{Base.UUID}
    known = packages()
    pending = Base.UUID[uuid for uuid in (Base.PkgId(mod).uuid for mod in libraries) if uuid !== nothing]
    found = Set{Base.UUID}()
    while !isempty(pending)
        uuid = pop!(pending)
        uuid in found && continue
        push!(found, uuid)
        package = get(known, uuid, nothing)
        package === nothing || append!(pending, package.deps)
    end
    return found
end

"""
The parts that stand for the code of the libraries that a walk reached: the Julia version, and the
entry in the Manifest of each package of `libraries` and of the packages that they depend on.
"""
function library_parts(libraries::Set{Module})::Vector{Pair{String,String}}
    known = packages()
    parts = ["Julia" => bytes2hex(sha1(string(VERSION)))]
    for uuid in dependencies(libraries)
        ## A package in no environment of the load path has no entry, as for `changeable`.
        ## TODO: a package that the environment develops, reached only through a library, is not followed.
        package = get(known, uuid, nothing)
        (package === nothing || package.changeable) && continue
        push!(parts, "package $(package.name)" => bytes2hex(sha1(package.text)))
    end
    return parts
end

# ---------------------------------------------------------------------------
# The walk
# ---------------------------------------------------------------------------

"""
A walk of the code reachable from some roots, which keeps what is still to follow in a list instead
of recursing, so that its depth does not depend on how deep the code goes. Each step remembers the
step that reached it, so that a warning about a step can show the way from a root to that step.
"""
mutable struct Walk
    world::UInt
    seen::IdDict{Any,Nothing}
    parts::Vector{Pair{String,String}}
    untracked::Vector{String}
    tuned::Vector{Any}
    ## Each a thing to follow and the index in `steps` of the step that reached it, 0 for a root.
    pending::Vector{Tuple{Any,Int}}
    steps::Vector{Tuple{Any,Int}}
    step::Int
    ## The types of changeable modules whose values the walk can reach, and the methods that wait
    ## until it can call them, each with the library whose function it adds to, or `nothing`, and the step
    ## that found it.
    reached::Dict{Core.TypeName,Vector{Any}}
    waiting::Vector{Tuple{Union{Nothing,Module},Method,Int}}
    ## The modules of the libraries whose functions, types or values the walk reached.
    libraries::Set{Module}
    ## Whether the value that the walk is in holds a live object, which it did not enter, and the globals and closures that
    ## do, each with its name and the module that defines it.
    live::Bool
    objects::Vector{Tuple{String,Any,Module}}
    ## The files of the methods in `Main` that the walk followed.
    scripts::Set{String}
end
Walk(world::UInt) = Walk(world, IdDict{Any,Nothing}(), Pair{String,String}[], String[], [], [], [], 0,
    Dict{Core.TypeName,Vector{Any}}(), [], Set{Module}(), false, [], Set{String}())

"""The methods of a callable type, to follow."""
struct MethodsOf
    F::Type
end

"""
A type that a method declares for an argument, to follow. Its layout is part of the revision, but
unlike a type that the code names, no value of it comes with it: the callers give the values.
"""
struct Declared
    type::Any
end

follow!(walk::Walk, @nospecialize(x))::Nothing = (push!(walk.pending, (x, walk.step)); nothing)

"""Follow everything pending. A step that fails adds its reason to `untracked`; the walk goes on."""
function finish!(walk::Walk)::Nothing
    while !isempty(walk.pending)
        x, from = pop!(walk.pending)
        push!(walk.steps, (x, from))
        walk.step = length(walk.steps)
        try
            x isa Method ? enter!(walk, x) : x isa MethodsOf ? visit_methods!(walk, x.F) :
                x isa Declared ? (x.type isa Type && visit_type!(walk, x.type, false)) : visit!(walk, x)
        catch error
            push!(walk.untracked, "could not follow $(way(walk)): $(sprint(showerror, error))")
            @debug "Could not follow code" exception=(error, catch_backtrace())
        end
    end
    walk.step = 0
    return nothing
end

"""
Whether the walk can call `method`, which adds to a function of `library`, or of a changeable module
when `library` is `nothing`. The code of a library, and of the packages that depend on it, may call
a method of its function, so the walk must reach one of them: `known` are the packages that the walk
reached, with their dependencies. Besides, each argument of the method must admit a value that the
walk can reach (see [`admits`](@ref)).
"""
function callable(walk::Walk, method::Method, library::Union{Nothing,Module}, known::Set{Base.UUID})::Bool
    library === nothing || reached(known, library) || return false
    parameters = Base.unwrap_unionall(method.sig).parameters
    ## The function comes first; a keyword method has the keywords and the function first.
    skip = parameters[1] === typeof(Core.kwcall) ? 3 : 1
    return all(parameter -> admits(walk, known, parameter, method.sig), parameters[skip+1:end])
end

"""
Whether the type `x`, of an argument of a method with the signature `signature`, admits a value
that the walk can reach: a value of a type of a changeable module that the walk reached, or of a
type of a library that it reached, such as `Base`.
"""
function admits(walk::Walk, known::Set{Base.UUID}, @nospecialize(x), @nospecialize(signature))::Bool
    x isa UnionAll && return admits(walk, known, x.body, UnionAll(x.var, signature))
    x isa Union && return admits(walk, known, x.a, signature) || admits(walk, known, x.b, signature)
    x isa Core.TypeofVararg && return !isdefined(x, :T) || admits(walk, known, x.T, signature)
    x isa TypeVar && return admits(walk, known, x.ub, signature)
    x isa DataType || return true
    changeable(parentmodule(x)) || return reached(known, parentmodule(x)) &&
        all(parameter -> admits(walk, known, parameter, signature), x.parameters)
    ## The type variables of the signature, as in `f(::Project{N}) where N`, take any value.
    whole = Base.rewrap_unionall(x, signature)
    return any(type -> typeintersect(type, whole) !== Union{}, get(walk.reached, x.name, ()))
end

"""Whether the library `mod` is `Base` or `Core`, or a package of `known`."""
reached(known::Set{Base.UUID}, mod::Module)::Bool =
    (root = Base.moduleroot(mod); root === Base || root === Core || Base.PkgId(root).uuid in known)

"""The names on the way from a root to the current step, such as `Main.f → Main.TABLE`."""
function way(walk::Walk)::String
    names = String[]
    i = walk.step
    while i != 0
        x, i = walk.steps[i]
        x isa Method && push!(names, string(x.module, '.', x.name))
        x isa GlobalRef && push!(names, string(x.mod, '.', x.name))
    end
    return join(reverse!(unique!(names)), " → ")
end

"""
    code_revision(roots, last=nothing) -> CodeRevision

The revision of the code reachable from `roots`: methods, functions and closures, and types. A
root method of a library counts by the entry of its package in the Manifest, as the libraries that
the walk reaches do.

`last` is the revision that the same roots had before. The hash changes also when a global that holds a live object, such
as a model that a script builds, was defined again since then.

When the walk itself fails, the hash is `"not tracked"`, and `untracked` gives the reason.

A walk can take 100 ms, so its result stays until Julia gets a new method. After a [`tune!`](@ref), only the parts of the tuned
constants are made again.
"""
function code_revision(roots::AbstractVector, last::Union{Nothing,CodeRevision}=nothing)::CodeRevision
    world = Base.get_world_counter()
    known = @lock LOCK begin
        first(REVISIONS[]) == world || (REVISIONS[] = world => Dict{Vector{Any},CodeRevision}())
        get(Base.last(REVISIONS[]), roots, nothing)
    end
    if known === nothing
        known = walked(roots, world)
        @lock LOCK first(REVISIONS[]) == world && (Base.last(REVISIONS[])[collect(Any, roots)] = known)
    end
    (known.hash == "not tracked" || last === nothing && isempty(known.tuned)) && return known
    redefined = last === nothing ? 0 : last.redefined + (last.objects != known.objects)
    redefined == 0 && isempty(known.tuned) && return known
    current = Dict(map(part, known.tuned))
    parts = [name => get(current, name, hash) for (name, hash) in known.parts]
    redefined == 0 || push!(parts, "redefined objects" => string(redefined))
    return CodeRevision(parts, known.untracked, known.objects, redefined, known.tuned)
end
# The revisions of one world age, by their roots.
const REVISIONS = Ref{Pair{UInt,Dict{Vector{Any},CodeRevision}}}(UInt(0) => Dict{Vector{Any},CodeRevision}())

# The revision of the code reachable from `roots` in the world age `world`, from a walk of that code.
function walked(roots::AbstractVector, world::UInt)::CodeRevision
    walk = Walk(world)
    try
        for root in roots
            root isa Method && !changeable(root.module) ? push!(walk.libraries, Base.moduleroot(root.module)) : follow!(walk, root)
        end
        append!(walk.waiting, ((library, method, 0) for (library, method) in extensions(walk.world)))
        ## A method waits until the walk can call it, which a later step may make possible.
        while true
            finish!(walk)
            known = dependencies(walk.libraries)
            ready = map(((library, method, _),) -> callable(walk, method, library, known), walk.waiting)
            any(ready) || break
            append!(walk.pending, ((method, step) for (_, method, step) in walk.waiting[ready]))
            walk.waiting = walk.waiting[.!ready]
        end
    catch error
        ## Each step catches its own errors: this is an error of the walk itself.
        @error "Could not follow the code of a computation" exception=(error, catch_backtrace()) maxlog=1
        return CodeRevision("not tracked", [], ["the code could not be followed: $(sprint(showerror, error))"], 0, 0, [])
    end
    append!(walk.parts, library_parts(walk.libraries))
    foreach(((name, x, owner),) -> add_definition!(walk, name, x, owner), walk.objects)
    objects = sum((hash(objectid(x), hash(name)) for (name, x, _) in walk.objects); init=UInt(0))
    ## Closures, among others, share one name, so the same part can appear more than once.
    unique!(sort!(walk.parts))
    return CodeRevision(walk.parts, sort!(unique!(walk.untracked)), objects, 0, walk.tuned)
end

function enter!(walk::Walk, method::Method)::Nothing
    haskey(walk.seen, method) && return nothing
    walk.seen[method] = nothing
    found = content(method)
    push!(walk.parts, found.name => found.hash)
    Base.moduleroot(method.module) === Main && push!(walk.scripts, String(method.file))
    append!(walk.untracked, found.untracked)
    foreach(name -> follow!(walk, name), found.names)
    foreach(type -> follow!(walk, Declared(type)), found.declared)
    return nothing
end

"""Follow one name or value: globals, functions with their methods, types, and constant data."""
function visit!(walk::Walk, @nospecialize(x))::Nothing
    if x isa Tuned
        haskey(walk.seen, x) && return nothing
        walk.seen[x] = nothing
        push!(walk.tuned, x)
        push!(walk.parts, part(x))
    elseif x isa GlobalRef
        haskey(walk.seen, x) && return nothing
        walk.seen[x] = nothing
        ## A task that runs since before a constant was defined again still sees the old value, so ask in the world of the walk.
        Base.invoke_in_world(walk.world, isdefined, x.mod, x.name) || return nothing
        value = Base.invoke_in_world(walk.world, getglobal, x.mod, x.name)
        ## A name that a module imports, such as `stdout`, belongs to the module that defines it. A
        ## name that two modules export with the same value has no single owner.
        owner = try
            Base.binding_module(x.mod, x.name)
        catch
            x.mod
        end
        changeable(owner) || push!(walk.libraries, Base.moduleroot(owner))
        ## The caches of this module hold methods with their compiled code: hashing them took minutes,
        ## and they change with every revision.
        owner === (@__MODULE__) && return nothing
        if !(value isa Union{Function,Type,Module}) && changeable(owner)
            ## TODO: a global that is reassigned, or constant data that is changed in place, changes
            ## no method, so the revision shows it only after the next method definition.
            isconst(owner, x.name) || push!(walk.untracked, "it reads the variable $(owner).$(x.name), which is not `const`")
            add_value!(walk, "$(owner).$(x.name)", value, owner)
        else
            follow!(walk, value)
        end
    elseif x isa Type
        visit_type!(walk, x, true)
    elseif x isa Function
        follow!(walk, MethodsOf(typeof(x)))
        ## A closure carries the values it captured.
        if !Base.issingletontype(typeof(x)) && !haskey(walk.seen, x)
            walk.seen[x] = nothing
            add_value!(walk, "captured by $(normal(typeof(x)))", x, parentmodule(typeof(x)))
        end
    end
    return nothing
end

# The changeable methods of each callable type, for one world age. Listing the methods of large
# library functions, such as `getindex`, is most of the cost of a walk.
const METHODS = Ref{Pair{UInt,IdDict{Any,Vector{Method}}}}(UInt(0) => IdDict{Any,Vector{Method}}())

"""
Follow every method of the function or callable object whose type is `F`, also with keyword
arguments, in changeable modules, once the walk can call it (see [`callable`](@ref)).
"""
function visit_methods!(walk::Walk, @nospecialize(F::Type))::Nothing
    ## A call with keywords, `Core.kwcall(keywords, f, ...)`, also refers to `f`, whose keyword
    ## methods are followed with it. The methods of `kwcall` are every keyword method of every
    ## function.
    F === typeof(Core.kwcall) && return nothing
    haskey(walk.seen, (:call, F)) && return nothing
    walk.seen[(:call, F)] = nothing
    ## A function can be an argument too, as in `show(io, ::typeof(f))`.
    if F isa DataType && !(F <: Type)
        changeable(parentmodule(F)) ? reach!(walk, F) : push!(walk.libraries, Base.moduleroot(parentmodule(F)))
    end
    lists = @lock LOCK begin
        first(METHODS[]) == walk.world || (METHODS[] = walk.world => IdDict{Any,Vector{Method}}())
        last(METHODS[])
    end
    found = @lock LOCK get(lists, F, nothing)
    if found === nothing
        found = Method[]
        for signature in (Tuple{F,Vararg{Any}}, Tuple{typeof(Core.kwcall),Any,F,Vararg{Any}})
            matches = Base._methods_by_ftype(signature, -1, walk.world)
            matches === nothing && continue
            append!(found, (match.method for match in matches if changeable(match.method.module)))
        end
        @lock LOCK lists[F] = found
    end
    ## `code_revision` follows each method once the walk can call it.
    foreach(method -> push!(walk.waiting, (nothing, method, walk.step)), found)
    return nothing
end

# A redefinition makes a new type, so the part of a type stays valid for the session.
const TYPES = IdDict{DataType,Pair{String,String}}()

"""
Follow the type `x`: its layout, its parameters and its supertypes, and, when the walk reaches a
`value` of it, its constructors and the types of its fields, whose values come with it.
"""
function visit_type!(walk::Walk, @nospecialize(x::Type), value::Bool)::Nothing
    T = Base.unwrap_unionall(x)
    T isa DataType || return nothing
    changeable(parentmodule(T)) ? (value && reach!(walk, x)) : push!(walk.libraries, Base.moduleroot(parentmodule(T)))
    key = value ? (:value, T) : T
    haskey(walk.seen, key) && return nothing
    walk.seen[key] = nothing
    foreach(parameter -> follow!(walk, value ? parameter : Declared(parameter)), T.parameters)
    value || T <: Function || !changeable(parentmodule(T)) || push!(walk.parts, type_part(T))
    value || return follow!(walk, Declared(supertype(T)))
    ## Constructors, also those that extend `Base` functions for this type.
    follow!(walk, MethodsOf(Type{T}))
    ## The methods of one function or closure. An abstract type, such as a field `::Function`, would
    ## bring in every function: the value in the field is followed instead. The type of a closure
    ## that captures variables has their types as parameters, which its code leaves free.
    T <: Function && return isabstracttype(T) ? nothing :
        follow!(walk, MethodsOf(Base.has_free_typevars(T) ? T.name.wrapper : T))
    changeable(parentmodule(T)) || return nothing
    push!(walk.parts, type_part(T))
    follow!(walk, Declared(supertype(T)))
    isstructtype(T) && !isabstracttype(T) && foreach(type -> follow!(walk, type), fieldtypes(T))
    return nothing
end

"""The part of the type `T`: its name, its supertype, and the names and the types of its fields."""
function type_part(T::DataType)::Pair{String,String}
    known = @lock LOCK get(TYPES, T, nothing)
    known === nothing || return known
    fields = isstructtype(T) && !isabstracttype(T) ? collect(zip(fieldnames(T), fieldtypes(T))) : []
    part = "type $(normal(T))" => bytes2hex(sha1(string(normal(T.name.wrapper), " <: ",
        normal(supertype(T)), ' ', join(("$name::$(normal(type))" for (name, type) in fields), ','))))
    @lock LOCK TYPES[T] = part
    return part
end

"""
Note that the walk can reach values of the type `x`, of a changeable module, under its name and the
names of its supertypes in changeable modules, so that [`admits`](@ref) finds it for any of them.
"""
function reach!(walk::Walk, @nospecialize(x::Type))::Nothing
    T = Base.unwrap_unionall(x)
    ## A type with free type variables, such as the type of a field of a parametric type, stands for
    ## all of its parameters.
    x = Base.has_free_typevars(x) ? T.name.wrapper : x
    while T !== Any
        if changeable(parentmodule(T))
            types = get!(Vector{Any}, walk.reached, T.name)
            any(known -> known === x, types) || push!(types, x)
        end
        T = supertype(T)
    end
    return nothing
end

# ---------------------------------------------------------------------------
# Values
# ---------------------------------------------------------------------------

"""Add the value `x` of a global, or of a closure, that `owner` defines, under `name`."""
function add_value!(walk::Walk, name::String, @nospecialize(x), owner::Module)::Nothing
    walk.live = false
    push!(walk.parts, name => value_hash(walk, x))
    walk.live && push!(walk.objects, (name, x, owner))
    return nothing
end

"""
Add what tells an edit of the definition of `x`, which holds a live object, whose contents are no part of the hash:

    edit while Julia runs       makes another object      `objects` changes
    edit while Julia is closed  changes a source file     the hash of the source files changes

Julia keeps no source of a value, so any edit of these files counts: those of the package that defines `x`, or the
scripts that this session loaded. If no script defines `x`, as when the user typed it in the REPL, there is nothing to
compare after a restart, and `untracked` warns the user.
"""
function add_definition!(walk::Walk, name::String, @nospecialize(x), owner::Module)::Nothing
    root = Base.moduleroot(owner)
    files, hash = source_files(root === Main ? walk.scripts : root)
    push!(walk.parts, "source files of $(root === Main ? name : nameof(root))" => hash)
    root === Main || return nothing
    ## The name with an assignment, such as `const MODEL = `. A closure has no name, but its method has a file.
    assigned = Regex("\\b\\Q$(last(split(name, '.')))\\E\\b[^=\\n]*=(?!=)")
    x isa Function || any(file -> contains(source(file), assigned), files) ||
        push!(walk.untracked, "no script defines `$name`, so a change of it made while Julia is closed goes unseen")
    return nothing
end

# The text of each source file when this session first saw it. For a script, that is when Julia loads it, so an edit that Julia
# has not loaded is not taken for the code that runs.
const SOURCES = Dict{String,String}()
source(file::String)::String = @lock LOCK get!(() -> read(file, String), SOURCES, file)

# The scripts that this session loaded into `Main`: the program that Julia runs, and each file that it includes.
const LOADED = Set{String}()
loaded_files()::Vector{String} = @lock LOCK collect(LOADED)
loaded!(mod::Module, file::String)::Nothing =
    (Base.moduleroot(mod) === Main && isfile(file) && @lock LOCK (source(file); push!(LOADED, file)); nothing)

# The source files of each package, and of each set of scripts that a walk reached, with the hash of their texts. The first answer
# stays, so that a script loaded later leaves the revisions as they are.
const SOURCE_FILES = Dict{Any,Pair{Vector{String},String}}()

"""
The files that can define a global, and the hash of their texts: the Julia files of a package, or, for a global of `Main`, the
scripts `reached` by the walk and those that Julia loaded.
"""
source_files(from)::Pair{Vector{String},String} = @lock LOCK get!(SOURCE_FILES, from) do
    files = sort!(filter(isfile, candidates(from)))
    files => bytes2hex(sha1(join((source(file) for file in files), '\0')))
end
candidates(reached::Set{String})::Vector{String} = collect(union(reached, LOADED))
function candidates(package::Module)::Vector{String}
    folder = pkgdir(package)
    folder === nothing && return String[]
    return [joinpath(path, file) for part in ("src", "ext") if isdir(joinpath(folder, part))
        for (path, _, files) in walkdir(joinpath(folder, part)) for file in files if endswith(file, ".jl")]
end

function __init__()
    Base.generating_output() && return nothing
    isempty(PROGRAM_FILE) || loaded!(Main, abspath(PROGRAM_FILE))
    push!(Base.include_callbacks, (mod, file) -> loaded!(mod, String(file)))
    return nothing
end

"""A hash of a value by its structure. The walk follows the functions and types found inside."""
function value_hash(walk::Walk, @nospecialize(x))::String
    context = SHA1_CTX()
    value_hash!(walk, context, x, IdDict{Any,Nothing}())
    return bytes2hex(digest!(context))
end

# The hash of each mutable value when the walk first saw it, and whether it held a live object then, by object identity. The weak reference
# tells the value from a new one at the same address.
const FIRST_SEEN = Dict{UInt,Tuple{WeakRef,String,Bool}}()

"""
    plain(T) -> Bool

Whether the type `T` says that its values hold only plain data: numbers, text, functions, and collections and
structs of them. The hash looks inside a mutable value only then.

Any other mutable value may hold the state of the running program, which is no part of the code. A figure on screen is
one: its fields lead to windows, tasks and all the data that it draws. Such a value counts by its type alone, so the
hash never enters it. The type decides, because looking at the contents to find out would already be the walk to avoid:

    mutable struct Settings; gain::Float64; names::Vector{String}; end    plain: counts by its contents
    mutable struct Screen; scene::Scene; config::Any; end                 may hold anything: counts by its type
"""
function plain(@nospecialize(T), inside::Vector{Any}=[])::Bool
    T isa Union && return plain(T.a, inside) && plain(T.b, inside)
    T isa DataType || return false
    ## A value behind a lock changes while the program runs, as a cache does.
    T <: Union{Ptr,Base.Lockable} && return false
    T <: Union{ATOM,Function,Type,Module,CODE} && return true
    T <: COLLECTION && return plain(eltype(T), inside)
    ## A tuple type of any length, such as `Tuple{Vararg{Int}}`, has no list of fields.
    T <: Tuple && return all(type -> plain(Base.unwrapva(type), inside), T.parameters)
    (isabstracttype(T) || Base.datatype_fieldcount(T) === nothing) && return false
    ## A type that holds itself, such as a list of nodes, is plain if its other fields are.
    any(known -> known === T, inside) && return true
    push!(inside, T)
    return all(type -> plain(type, inside), fieldtypes(T))
end

const ATOM = Union{Number,AbstractString,Symbol,Char,Nothing,Missing,Regex,Enum}
const CODE = Union{Method,Core.MethodInstance,Core.CodeInstance}
# The hash always looks inside these, and decides for each element. A box holds a variable that a closure captured and changes.
const COLLECTION = Union{Array,BitArray,Dict,IdDict,Set,Base.RefValue,Core.Box}

"""
Add `x` to `context`; a `context` of `nothing` only follows the functions and types inside `x`.

A mutable value keeps the hash it had when first seen, even when it changes in place: counters and
caches that the project fills would otherwise change the revision on every run. A new object, such as
the value of a constant defined again, is hashed again. When the walk meets a mutable value a second
time, it adds the hash of that value again, or `<cycle>` when the value holds itself: the hash does not
depend on the order in which the walk meets the values.
"""
function value_hash!(walk::Walk, context, @nospecialize(x), seen::IdDict{Any,Nothing})::Nothing
    put(parts...) = context === nothing || put!(context, parts)
    if x isa Function || x isa Type
        put(x isa Type ? x : typeof(x))
        follow!(walk, x isa Type ? x : MethodsOf(typeof(x)))
        if x isa Function && !Base.issingletontype(typeof(x))
            for i in 1:nfields(x)
                isdefined(x, i) && value_hash!(walk, context, getfield(x, i), seen)
            end
        end
    elseif x isa Module
        put(x)
    elseif x isa ATOM
        put(typeof(x), ':', x)
    elseif x isa CODE
        ## A method is code: the walk follows it as code. Its fields hold the code compiled for it,
        ## which reaches every type that this code uses and changes as Julia compiles more.
        method = x isa Method ? x : x isa Core.MethodInstance ? x.def : x.def.def
        put(method isa Method ? method.sig : method)
        method isa Method && follow!(walk, method)
    elseif x isa Base.Lockable || ismutable(x) && !(x isa COLLECTION || plain(typeof(x)))
        put("<live ", typeof(x), ">")
        follow!(walk, typeof(x))
        ## A lock has no contents that an edit could change.
        x isa Base.AbstractLock || (walk.live = true)
    elseif ismutable(x)
        known = @lock LOCK get(FIRST_SEEN, objectid(x), nothing)
        known, was_live = known !== nothing && known[1].value === x ? known[2:3] : (nothing, false)
        if haskey(seen, x)
            ## Met before in this walk: its stored hash, or a cycle while the walk is still inside `x`.
            put(something(known, "<cycle>"))
        else
            seen[x] = nothing
            inner, outside = known === nothing ? SHA1_CTX() : nothing, walk.live
            walk.live = false
            contents!(walk, inner, x, seen)
            if known === nothing
                known, was_live = bytes2hex(digest!(inner)), walk.live
                @lock LOCK FIRST_SEEN[objectid(x)] = (WeakRef(x), known, was_live)
            end
            ## A list that was empty and gets its first live object, such as a list of open windows, is no edit either.
            walk.live = outside || was_live
            put(known)
        end
    else
        contents!(walk, context, x, seen)
    end
    return nothing
end

"""Add the text of `parts` to `context`. The name of a type leaves out the counters in generated names, see [`normal`](@ref)."""
put!(context::SHA1_CTX, parts::Tuple)::Nothing =
    (update!(context, codeunits(string((part isa Type ? normal(part) : repr(part) for part in parts)..., '\x1f'))); nothing)

"""Add the elements or fields of `x` to `context`, as [`value_hash!`](@ref) does."""
function contents!(walk::Walk, context, @nospecialize(x), seen::IdDict{Any,Nothing})::Nothing
    put(parts...) = context === nothing || put!(context, parts)
    ## The methods of its type may run on it.
    follow!(walk, typeof(x))
    ## Elements with unused bytes between their fields, such as those of a `Tuple{Float64,Bool}`, are hashed one by one
    ## below, because these bytes can hold anything.
    if x isa Array && isbitstype(eltype(x)) && Base.packedsize(eltype(x)) == sizeof(eltype(x))
        put(typeof(x), size(x))
        ## A dynamic call: hashing the bytes of an array whose type is known only at run time is code that a
        ## package loaded later can invalidate.
        context === nothing || Base.invokelatest(array -> update!(context, reinterpret(UInt8, vec(array))), x)
    elseif x isa Union{AbstractDict,AbstractSet}
        put(typeof(x), length(x))
        ## Each element, or each key-value pair of a dictionary, has a hash of its own. Their sum does
        ## not depend on the order of `x`, which depends on its history.
        total = UInt128(0)
        for element in x
            inner = context === nothing ? nothing : SHA1_CTX()
            value_hash!(walk, inner, element, seen)
            inner === nothing || (total += first(reinterpret(UInt128, digest!(inner)[1:16])))
        end
        put(total)
    elseif x isa AbstractArray
        put(typeof(x), size(x))
        for i in eachindex(x)
            isassigned(x, i) ? value_hash!(walk, context, x[i], seen) : put("<undef>")
        end
    elseif x isa Tuple
        put(typeof(x), length(x))
        foreach(element -> value_hash!(walk, context, element, seen), x)
    else
        ## Structs, named tuples, `Ref` and the boxes of captured variables: field by field.
        put(typeof(x))
        for i in 1:nfields(x)
            isdefined(x, i) ? value_hash!(walk, context, getfield(x, i), seen) : put("<undef>")
        end
    end
    return nothing
end

"""Empty the tables that keep answers for the session."""
function forget!()::Nothing
    foreach(empty!, (CHANGEABLE, CONTENTS, TYPES, SOURCES, LOADED, SOURCE_FILES, FIRST_SEEN))
    PACKAGES[] = nothing
    EXTENSIONS[] = UInt(0) => []
    METHODS[] = UInt(0) => IdDict{Any,Vector{Method}}()
    return nothing
end

end
