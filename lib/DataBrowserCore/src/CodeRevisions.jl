"""
The revision of the code that a computation runs: a content hash of every method, type and constant
that the computation can reach by name from its roots, in modules that can change during a session.
The roots of a computation are the methods, functions and types that it starts from, which the
workspace gives.

Two definitions with the same source give the same revision, also in a new session, so running a
script again changes nothing, and the cache can keep a revision from one session to the next. The
revision follows only the code that can change during a session: `Main`, and the packages that an
environment develops from a local folder (`Pkg.develop`) or is itself, except DataBrowser's own
packages. Base, the standard library and every other package count through the Julia version and
the versions that the Manifest gives to the packages whose code the computation reaches, with
their dependencies.

The revision reads the code without running it, and takes in every method that a computation may
call: every method of a reached function is part of it, and so is every project method added to a
library function for a type that the computation reaches, such as `Base.show` for a project type. A
project method added to a library function for library types only, such as `Base.:+` for two
vectors, is part of the revision of every computation. The revision lists in `untracked` the code
that it cannot follow. See
`research_notes/code-change-detection/design.md`.
"""
module CodeRevisions

using SHA: sha1, SHA1_CTX, update!, digest!
import TOML
using DataBrowserAPI: AbstractProject, AbstractDataSource

export CodeRevision, code_revision

"""
The hash of the code a computation can reach, and the reasons some of that code may change unseen.
`parts` gives the hash of each method, type and value, to tell what changed.
"""
struct CodeRevision
    hash::String
    parts::Vector{Pair{String,String}}
    untracked::Vector{String}
end

# ---------------------------------------------------------------------------
# Which modules can change
# ---------------------------------------------------------------------------

# Answers per module, kept for the session, as Julia keeps each module until it exits.
const CHANGEABLE = IdDict{Module,Bool}()
const LOCK = ReentrantLock()

"""
Whether code in `mod` can change during a session: `Main` and the modules made in it, and the
packages that an environment of the load path develops from a local folder (`Pkg.develop`), or that
an environment is itself. DataBrowser's own packages count as libraries (see [`databrowser`](@ref)),
and so do packages that are in no environment, such as the one VS Code loads into the session.
"""
function changeable(mod::Module)::Bool
    return @lock LOCK get!(CHANGEABLE, mod) do
        root = Base.moduleroot(mod)
        databrowser(root) && return false
        (root === Base || root === Core) && return false
        root === Main && return true
        return Base.PkgId(root).uuid in developed()
    end
end

const DEVELOPED = Ref{Union{Nothing,Set{Base.UUID}}}(nothing)

"""The packages that the environments of the load path develop from a local folder, or are."""
function developed()::Set{Base.UUID}
    known = @lock LOCK DEVELOPED[]
    known === nothing || return known
    found = Set{Base.UUID}()
    for environment in Base.load_path()
        project = Base.env_project_file(environment)
        project isa String || continue
        uuid = get(TOML.parsefile(project), "uuid", nothing)
        uuid === nothing || push!(found, Base.UUID(uuid))
        manifest = Base.project_file_manifest_path(project)
        manifest === nothing && continue
        for (_, entries) in get(TOML.parsefile(manifest), "deps", Dict())
            for entry in entries
                haskey(entry, "path") && push!(found, Base.UUID(entry["uuid"]))
            end
        end
    end
    @lock LOCK DEVELOPED[] = found
    return found
end

# ---------------------------------------------------------------------------
# One method: its text and what it refers to
# ---------------------------------------------------------------------------

"""
The content of one method: its name, a hash of its lowered code, and the globals and values it
refers to.
"""
struct MethodContent
    name::String
    hash::String
    names::Vector{Any}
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
    append!(names, parameters[(own ? 2 : 1):end])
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
    name = string(method.module, '.', normal(method.name), ' ', normal(method.sig))
    found = MethodContent(name, bytes2hex(sha1(take!(io))), names, untracked)
    @lock LOCK CONTENTS[method] = found
    return found
end

"""Write one lowered statement without slot names or line numbers, and collect what it refers to."""
function write_statement!(io::IO, names::Vector{Any}, untracked::Vector{String}, code, @nospecialize(x))
    if x isa Expr
        callee = isempty(x.args) ? nothing : x.args[1]
        if x.head === :call && callee isa GlobalRef && haskey(DYNAMIC, callee) &&
                !(callee.name === :getglobal && length(x.args) == 3 && literal(x.args[3]))
            push!(untracked, "calls $(DYNAMIC[callee])")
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
    end
end

literal(@nospecialize(x))::Bool = x isa QuoteNode || x isa Symbol

# ---------------------------------------------------------------------------
# Project methods on library functions
# ---------------------------------------------------------------------------

# The methods that changeable modules add to library functions, for one world age.
const EXTENSIONS = Ref{Pair{UInt,Vector{Tuple{Method,Vector{Core.TypeName}}}}}(UInt(0) => [])

"""
The methods that changeable modules add to functions they do not own, such as `Base.show` for a
project type, each with the changeable types of its signature. Library code may call any of them
with a value of these types, so each counts for every computation that reaches one of its types,
or for every computation when it has none. DataBrowser's own functions are left out, because the
roots of each computation already include the project methods of the DataBrowser functions that
it calls.
"""
function extensions(world::UInt)::Vector{Tuple{Method,Vector{Core.TypeName}}}
    known = @lock LOCK EXTENSIONS[]
    first(known) == world && return last(known)
    found = Tuple{Method,Vector{Core.TypeName}}[]
    Base.visit(Core.methodtable) do method
        changeable(method.module) || return
        library(method) || return
        ## A replaced method stays in the table; keep only the methods of this world.
        live = Base._methods_by_ftype(method.sig, -1, world)
        live !== nothing && any(match -> match.method === method, live) || return
        types = Core.TypeName[]
        own_types!(types, method.sig)
        push!(found, (method, unique!(types)))
    end
    @lock LOCK EXTENSIONS[] = world => found
    return found
end

# Add to `types` the changeable types that the type `x` names, also in its parameters.
function own_types!(types::Vector{Core.TypeName}, @nospecialize(x))::Nothing
    if x isa UnionAll
        own_types!(types, Base.unwrap_unionall(x))
    elseif x isa Union
        own_types!(types, x.a)
        own_types!(types, x.b)
    elseif x isa DataType
        changeable(parentmodule(x)) && push!(types, x.name)
        foreach(parameter -> own_types!(types, parameter), x.parameters)
    elseif x isa TypeVar
        own_types!(types, x.ub)
    end
    return nothing
end

# The entries of the Manifest of the active environment, read once per session: the packages
# that it describes change only between sessions.
const MANIFEST = Ref{Union{Nothing,Dict{Base.UUID,Tuple{String,Vector{Base.UUID}}}}}(nothing)

"""
The text that stands for each package of the Manifest of the active environment, with the
packages that it depends on. A package developed from a local folder has no text: the walk follows
its code, or it is a package of DataBrowser.
"""
function manifest()::Dict{Base.UUID,Tuple{String,Vector{Base.UUID}}}
    known = @lock LOCK MANIFEST[]
    known === nothing || return known
    found = Dict{Base.UUID,Tuple{String,Vector{Base.UUID}}}()
    project = Base.active_project()
    path = project === nothing ? nothing : Base.project_file_manifest_path(project)
    packages = path === nothing || !isfile(path) ? Dict() : get(TOML.parsefile(path), "deps", Dict())
    ## A dependency is named, or named with its uuid when two packages have its name.
    uuid(name) = Base.UUID(only(packages[name])["uuid"])
    for (name, entries) in packages, entry in entries
        deps = get(entry, "deps", String[])
        text = haskey(entry, "path") ? "" : join((name, entry["uuid"],
            (get(entry, key, "") for key in ("version", "git-tree-sha1", "repo-url", "repo-rev"))...), ' ')
        found[Base.UUID(entry["uuid"])] = (text, deps isa AbstractDict ? Base.UUID.(collect(values(deps))) : uuid.(deps))
    end
    @lock LOCK MANIFEST[] = found
    return found
end

"""
A hash of the Julia version and of the versions of the library packages in `libraries`, with every
package that they depend on. It stands for the code of these packages, which the walk does not
follow, and which changes only between sessions, when they are upgraded.
"""
function environment(libraries::Set{Module})::String
    entries = manifest()
    texts = [string(VERSION)]
    pending = Base.UUID[]
    for mod in libraries
        uuid = Base.PkgId(mod).uuid
        ## A package outside the Manifest, such as one of the default environment, has its version.
        uuid !== nothing && haskey(entries, uuid) ? push!(pending, uuid) : push!(texts, string(mod, ' ', pkgversion(mod)))
    end
    seen = Set{Base.UUID}()
    while !isempty(pending)
        uuid = pop!(pending)
        (uuid in seen || !haskey(entries, uuid)) && continue
        push!(seen, uuid)
        text, deps = entries[uuid]
        push!(texts, text)
        append!(pending, deps)
    end
    return bytes2hex(sha1(join(sort!(texts), '\n')))
end

"""Whether `method` adds to a function of a library, other than `read` or `process` of DataBrowser."""
function library(method::Method)::Bool
    parameters = Base.unwrap_unionall(method.sig).parameters
    F = parameters[1]
    ## A keyword method belongs to the function after `kwcall`.
    if F === typeof(Core.kwcall) && length(parameters) >= 3
        F = parameters[3]
    end
    ## `read` is `Base.read`; a `read` for a project or source is a method of DataBrowser's `read`.
    F === typeof(Base.read) && length(parameters) >= 2 &&
        parameters[2] isa Type && parameters[2] <: Union{AbstractProject,AbstractDataSource} && return false
    ## A constructor belongs to the module of its type.
    if F isa DataType && F <: Type && F.parameters[1] isa Type
        T = Base.unwrap_unionall(F.parameters[1])
        T isa DataType && return !changeable(parentmodule(T)) && !databrowser(parentmodule(T))
    end
    owner = F isa DataType ? parentmodule(F) : Main
    return !changeable(owner) && !databrowser(owner)
end

# The folder of DataBrowser's packages, such as `lib/DataBrowserCore`.
const PACKAGES = normpath(joinpath(@__DIR__, "..", ".."))

"""
Whether `mod` belongs to DataBrowser: a package whose name starts with `DataBrowser`, or another
package of the folder of DataBrowser's packages, such as Grafico. Their code is the same for every
computation, which they run but do not compute.
"""
function databrowser(mod::Module)::Bool
    root = Base.moduleroot(mod)
    startswith(String(nameof(root)), "DataBrowser") && return true
    folder = pkgdir(root)
    return folder !== nothing && normpath(dirname(folder) * "/") == PACKAGES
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
    ## The changeable types reached, and the library packages whose code the walk reached.
    types::Set{Core.TypeName}
    libraries::Set{Module}
    ## Each a thing to follow and the index in `steps` of the step that reached it, 0 for a root.
    pending::Vector{Tuple{Any,Int}}
    steps::Vector{Tuple{Any,Int}}
    step::Int
end
Walk(world::UInt) = Walk(world, IdDict{Any,Nothing}(), Pair{String,String}[], String[], Set{Core.TypeName}(), Set{Module}(), [], [], 0)

# Note that the walk reached the code of `mod`, when it is a library package.
function library!(walk::Walk, mod::Module)::Nothing
    root = Base.moduleroot(mod)
    (root === Main || root === Base || root === Core || changeable(root) || databrowser(root)) || push!(walk.libraries, root)
    return nothing
end

"""The methods of a callable type, to follow."""
struct MethodsOf
    F::Type
end

follow!(walk::Walk, @nospecialize(x))::Nothing = (push!(walk.pending, (x, walk.step)); nothing)

"""Follow everything pending. A step that fails adds its reason to `untracked`; the walk goes on."""
function finish!(walk::Walk)::Nothing
    while !isempty(walk.pending)
        x, from = pop!(walk.pending)
        push!(walk.steps, (x, from))
        walk.step = length(walk.steps)
        try
            x isa Method ? enter!(walk, x) : x isa MethodsOf ? visit_methods!(walk, x.F) : visit!(walk, x)
        catch error
            push!(walk.untracked, "could not follow $(way(walk)): $(sprint(showerror, error))")
            @debug "Could not follow code" exception=(error, catch_backtrace())
        end
    end
    walk.step = 0
    return nothing
end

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
    code_revision(roots) -> CodeRevision

The revision of the code reachable from `roots`: methods, functions and closures, and types.
`code_revision` leaves out a root method of a library, such as a method of DataBrowser that calls
the project's method, because the roots already include the project's methods that it calls.

When the walk itself fails, the hash is `"not tracked"`, and `untracked` gives the reason.
"""
function code_revision(roots::AbstractVector)::CodeRevision
    walk = Walk(Base.get_world_counter())
    try
        foreach(root -> !(root isa Method) || changeable(root.module) ? follow!(walk, root) : nothing, roots)
        finish!(walk)
        ## The methods added to library functions for the types reached, which can reach more types.
        added = true
        while added
            added = false
            for (method, types) in extensions(walk.world)
                haskey(walk.seen, method) && continue
                (isempty(types) || any(in(walk.types), types)) || continue
                follow!(walk, method)
                added = true
            end
            finish!(walk)
        end
    catch error
        ## Each step catches its own errors: this is an error of the walk itself.
        @error "Could not follow the code of a computation" exception=(error, catch_backtrace()) maxlog=1
        return CodeRevision("not tracked", [], ["the code could not be followed: $(sprint(showerror, error))"])
    end
    push!(walk.parts, "Julia and package versions" => environment(walk.libraries))
    ## Closures, among others, share one name, so the same part can appear more than once.
    unique!(sort!(walk.parts))
    return CodeRevision(bytes2hex(sha1(join(last.(walk.parts), '\n'))), walk.parts, sort!(unique!(walk.untracked)))
end

function enter!(walk::Walk, method::Method)::Nothing
    haskey(walk.seen, method) && return nothing
    walk.seen[method] = nothing
    found = content(method)
    push!(walk.parts, found.name => found.hash)
    append!(walk.untracked, found.untracked)
    foreach(name -> follow!(walk, name), found.names)
    return nothing
end

"""Follow one name or value: globals, functions with their methods, types, and constant data."""
function visit!(walk::Walk, @nospecialize(x))::Nothing
    if x isa GlobalRef
        haskey(walk.seen, x) && return nothing
        walk.seen[x] = nothing
        isdefined(x.mod, x.name) || return nothing
        value = getglobal(x.mod, x.name)
        ## A name that a module imports, such as `stdout`, belongs to the module that defines it. A
        ## name that two modules export with the same value has no single owner.
        owner = try
            Base.binding_module(x.mod, x.name)
        catch
            x.mod
        end
        changeable(owner) || library!(walk, owner)
        if !(value isa Union{Function,Type,Module}) && changeable(owner)
            ## TODO: a global that is reassigned, or constant data that is changed in place, changes
            ## no method, so the revision shows it only after the next method definition.
            isconst(owner, x.name) || push!(walk.untracked, "reads the global $(owner).$(x.name)")
            push!(walk.parts, "$(owner).$(x.name)" => value_hash(walk, value))
        else
            follow!(walk, value)
        end
    elseif x isa Type
        T = Base.unwrap_unionall(x)
        T isa DataType && visit_type!(walk, T)
    elseif x isa Function
        library!(walk, parentmodule(typeof(x)))
        follow!(walk, MethodsOf(typeof(x)))
        ## A closure carries the values it captured.
        if !Base.issingletontype(typeof(x)) && !haskey(walk.seen, x)
            walk.seen[x] = nothing
            push!(walk.parts, "captured by $(normal(typeof(x)))" => value_hash(walk, x))
        end
    end
    return nothing
end

# The changeable methods of each callable type, for one world age. Listing the methods of large
# library functions, such as `getindex`, is most of the cost of a walk.
const METHODS = Ref{Pair{UInt,IdDict{Any,Vector{Method}}}}(UInt(0) => IdDict{Any,Vector{Method}}())

"""
Follow every method of the function or callable object whose type is `F`, also with keyword
arguments, in changeable modules.
"""
function visit_methods!(walk::Walk, @nospecialize(F::Type))::Nothing
    ## A call with keywords, `Core.kwcall(keywords, f, ...)`, also refers to `f`, whose keyword
    ## methods are followed with it. The methods of `kwcall` are every keyword method of every
    ## function.
    F === typeof(Core.kwcall) && return nothing
    haskey(walk.seen, (:call, F)) && return nothing
    walk.seen[(:call, F)] = nothing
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
    foreach(method -> follow!(walk, method), found)
    return nothing
end

# A redefinition makes a new type, so the part of a type stays valid for the session.
const TYPES = IdDict{DataType,Pair{String,String}}()

function visit_type!(walk::Walk, T::DataType)::Nothing
    haskey(walk.seen, T) && return nothing
    walk.seen[T] = nothing
    foreach(parameter -> follow!(walk, parameter), T.parameters)
    ## Constructors, also those that extend `Base` functions for this type.
    follow!(walk, MethodsOf(Type{T}))
    ## The methods of one function or closure. An abstract type, such as a field `::Function`, would
    ## bring in every function: the value in the field is followed instead.
    T <: Function && return isconcretetype(T) ? follow!(walk, MethodsOf(T)) : nothing
    changeable(parentmodule(T)) || return library!(walk, parentmodule(T))
    push!(walk.types, T.name)
    fields = isstructtype(T) && !isabstracttype(T) ? collect(zip(fieldnames(T), fieldtypes(T))) : []
    part = @lock LOCK get(TYPES, T, nothing)
    if part === nothing
        part = "type $(normal(T))" => bytes2hex(sha1(string(normal(T.name.wrapper), " <: ",
            normal(supertype(T)), ' ', join(("$name::$(normal(type))" for (name, type) in fields), ','))))
        @lock LOCK TYPES[T] = part
    end
    push!(walk.parts, part)
    follow!(walk, supertype(T))
    foreach(((_, type),) -> follow!(walk, type), fields)
    return nothing
end

# ---------------------------------------------------------------------------
# Values
# ---------------------------------------------------------------------------

"""A hash of a value by its structure. The walk follows the functions and types found inside."""

function value_hash(walk::Walk, @nospecialize(x))::String
    context = SHA1_CTX()
    value_hash!(walk, context, x, IdDict{Any,Nothing}(), 0)
    return bytes2hex(digest!(context))
end

# The hash of each mutable value when the walk first saw it, by object identity. The weak reference
# tells a live object from a new one at the same address.
const FIRST_SEEN = Dict{UInt,Tuple{WeakRef,String}}()

"""
Add `x` to `context`; a `context` of `nothing` only follows the functions and types inside `x`.

A mutable value keeps the hash it had when first seen, even when it changes in place: counters and
caches that the project fills would otherwise change the revision on every run. A new object, such as
the value of a constant defined again, is hashed again.
"""
function value_hash!(walk::Walk, context, @nospecialize(x), seen::IdDict{Any,Nothing}, depth::Int)::Nothing
    put(text) = context === nothing || update!(context, codeunits(string(text, '\x1f')))
    if depth > 30
        put("<deep>")
    elseif x isa Function || x isa Type
        put(normal(x isa Type ? x : typeof(x)))
        follow!(walk, x isa Type ? x : MethodsOf(typeof(x)))
        if x isa Function && !Base.issingletontype(typeof(x))
            for i in 1:nfields(x)
                isdefined(x, i) && value_hash!(walk, context, getfield(x, i), seen, depth + 1)
            end
        end
    elseif x isa Module
        put(x)
    elseif x isa Union{Number,AbstractString,Symbol,Char,Nothing,Missing,Regex,Enum}
        put(string(typeof(x), ':', repr(x)))
    elseif !isbitstype(typeof(x)) && haskey(seen, x)
        put("<cycle>")
    elseif x isa Union{Task,IO,Base.AbstractLock,Ptr,Threads.Condition}
        put(string("<state ", typeof(x), ">"))
    elseif ismutable(x)
        seen[x] = nothing
        known = @lock LOCK get(FIRST_SEEN, objectid(x), nothing)
        known = known !== nothing && known[1].value === x ? known[2] : nothing
        inner = known === nothing ? SHA1_CTX() : nothing
        contents!(walk, inner, x, seen, depth)
        if known === nothing
            known = bytes2hex(digest!(inner))
            @lock LOCK FIRST_SEEN[objectid(x)] = (WeakRef(x), known)
        end
        put(known)
    else
        contents!(walk, context, x, seen, depth)
    end
    return nothing
end

"""Add the elements or fields of `x` to `context`, as [`value_hash!`](@ref) does."""
function contents!(walk::Walk, context, @nospecialize(x), seen::IdDict{Any,Nothing}, depth::Int)::Nothing
    put(text) = context === nothing || update!(context, codeunits(string(text, '\x1f')))
    if x isa Array && isbitstype(eltype(x))
        put(string(typeof(x), size(x)))
        ## A dynamic call: hashing the bytes of an array whose type is known only at run time is code that a
        ## package loaded later can invalidate.
        context === nothing || Base.invokelatest(array -> update!(context, reinterpret(UInt8, vec(array))), x)
    elseif x isa AbstractDict
        put(typeof(x))
        foreach(put, sort!(String[value_hash(walk, key) * value_hash(walk, value) for (key, value) in x]))
    elseif x isa AbstractArray
        put(string(typeof(x), size(x)))
        for i in eachindex(x)
            isassigned(x, i) ? value_hash!(walk, context, x[i], seen, depth + 1) : put("<undef>")
        end
    elseif x isa Union{Tuple,AbstractSet}
        put(string(typeof(x), length(x)))
        foreach(element -> value_hash!(walk, context, element, seen, depth + 1), x)
    else
        ## Structs, named tuples, `Ref` and the boxes of captured variables: field by field. The
        ## methods for the type of the value count, as for a type that the code names.
        put(normal(typeof(x)))
        follow!(walk, typeof(x))
        for i in 1:nfields(x)
            isdefined(x, i) ? value_hash!(walk, context, getfield(x, i), seen, depth + 1) : put("<undef>")
        end
    end
    return nothing
end

end
