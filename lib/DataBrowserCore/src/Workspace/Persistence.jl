# When a workspace closes, it saves the tables of its engine ([`Tables.jl`](Tables.md)) in one file,
# the *catalog*, `catalog.jls` in the folder `databrowser/<project name>` of the first Julia depot.
# The catalog keeps the tables of each source that the project opened, and the next session on a
# source loads its own: each computation is stale, and computes its
# revision before it runs (see [`Evaluate.jl`](Evaluate.md)). When the revision is the one that the
# catalog saved, the computation is computed, or failed, again without running, and its values come
# from their stores when something needs them. So a source item that did not change is not read
# again, and its items are not processed again, as long as their stores keep them, as a
# `DuckDBStore` does.
#
# The catalog holds only what the engine computes again at a loss: a catalog that cannot be read,
# as after an update of DataBrowser, is deleted, and every computation runs again. The computations
# given to `evaluate` are saved apart: when one of them cannot be read, as when its function is not
# defined in the next session, all of them are left out.

"""
    catalog_path(name) -> String

The file of the catalog of the project named `name`: `databrowser/<name>/catalog.jls` in the first
Julia depot. So the name has to be one directory name: an empty name, `.`, `..` or a name with a
path separator is an `ArgumentError`.
"""
function catalog_path(name::AbstractString)::String
    (isempty(name) || name in (".", "..") || isabspath(name) || basename(name) != name || occursin('\\', name) || occursin('\0', name)) &&
        throw(ArgumentError("project name '$name' must be one directory name without path separators"))
    return joinpath(isempty(DEPOT_PATH) ? homedir() : DEPOT_PATH[1], "databrowser", name, "catalog.jls")
end

# The fields of the engine that a new session computes again: the values that it holds, what the
# methods and the code of the project say, the runs of this session, the waits, the priorities and
# the queues.
const UNSAVED = (:held, :process_methods, :code, :signatures, :codes, :execution, :running, :again, :waiting, :changed, :priority, :want, :request,
    :queue, :pending, :marks, :settles, :ready, :demanded, :refreshes, :restates, :moves, :joins, :followed, :old_values, :output_ids, :given_ids,
    :evaluated, :computation, :type_counts, :earlier_hash)

"""
    save_catalog(workspace)

Save the tables of the engine of `workspace` in its catalog, for the next session on its source,
in place of the tables saved for that source before. The workspace has stopped. A failure keeps
the catalog as it was, with a warning.
"""
function save_catalog(workspace::Workspace)::Nothing
    ## TODO(perf): closing should cost O(1). Today it writes every table of the engine, about 7 µs
    ## per item: helpers should save what changed while the workspace runs.
    engine, path = workspace.engine, workspace.cache.catalog
    try
        mkpath(dirname(path))
        fields = Any[name in UNSAVED ? nothing : name === :ids ? (engine.ids.to_number, engine.ids.to_id) : getfield(engine, name) for name in fieldnames(Engine)]
        ## A computation given to `evaluate` whose function cannot be written leaves them all out.
        evaluated = try
            io = IOBuffer()
            Serialization.serialize(io, collect(engine.computation))
            take!(io)
        catch
            UInt8[]
        end
        ## The tables of each source stay serialized, so that saving one source reads no other.
        catalogs = try
            isfile(path) ? open(Serialization.deserialize, path)::Dict{String,Vector{UInt8}} : Dict{String,Vector{UInt8}}()
        catch
            Dict{String,Vector{UInt8}}()
        end
        io = IOBuffer()
        Serialization.serialize(io, (; fields, evaluated))
        catalogs[id(workspace.source)] = take!(io)
        open(io -> Serialization.serialize(io, catalogs), path * ".tmp", "w")
        mv(path * ".tmp", path; force=true)
    catch error
        rm(path * ".tmp"; force=true)
        @warn "The catalog of the workspace could not be saved: the next session starts from the one saved before" exception=(error, catch_backtrace())
    end
    return nothing
end

"""
    load_catalog(path, project, source) -> Engine

The engine that the catalog at `path` saved for `source`, with every computation stale and nothing
asked for; a new engine when there is no catalog for `source`, or when it cannot be read.
"""
function load_catalog(path::AbstractString, project::AbstractProject, source::AbstractDataSource)::Engine
    fresh = Engine()
    push!(fresh.process_methods, ProcessMethods(project, NoResult))
    isfile(path) || return fresh
    saved = try
        catalogs = open(Serialization.deserialize, path)::Dict{String,Vector{UInt8}}
        haskey(catalogs, id(source)) || return fresh
        found = Serialization.deserialize(IOBuffer(catalogs[id(source)]))
        length(found.fields) == fieldcount(Engine) || error("the catalog has the tables of another version of DataBrowser")
        found
    catch error
        @warn "The catalog of the workspace could not be read: everything is computed again" exception=error
        rm(path; force=true)
        return fresh
    end
    engine = Engine(Any[name in UNSAVED ? getfield(fresh, name) : name === :ids ? IdTable(field[1], field[2], ReentrantLock()) : field for (name, field) in zip(fieldnames(Engine), saved.fields)]...)
    for T in sort!(collect(keys(engine.type_numbers)); by=T -> engine.type_numbers[T])[2:end]
        push!(engine.process_methods, ProcessMethods(project, T))
    end
    evaluated = try
        isempty(saved.evaluated) ? Pair{Int32,Computation}[] : Serialization.deserialize(IOBuffer(saved.evaluated))
    catch
        Pair{Int32,Computation}[]
    end
    for (c, value) in evaluated
        engine.computation[c], engine.evaluated[value] = value, c
    end
    ## `hash` can differ from one session to the next, so the hashes of the catalog compare only
    ## with each other (see `count_root!`).
    union!(engine.earlier_hash, keys(engine.value_hash))
    ## Each computation is stale, and waits for its inputs, and the computations given to `evaluate`
    ## that were not read leave.
    fill!(engine.counts, 0)
    for c in 1:engine.computations
        state = engine.state[c]
        state == REMOVED && continue
        ## Its key is not given again: a new computation would keep its other cells.
        if engine.kind[c] == EVALUATE && !haskey(engine.computation, c)
            engine.state[c] = REMOVED
            foreach(e -> remove_edge!(engine, e), input_edges(engine, c))
            foreach(e -> remove_edge!(engine, e), reader_edges(engine, c))
            continue
        end
        engine.state[c], engine.changed[c] = STALE, true
        engine.counts[engine.kind[c] + 1, Int(STALE) + 1] += 1
        t = engine.tally[c]
        t == 0 || ((engine.kind[c] == READ ? type_counts!(engine, t).reads : type_counts!(engine, t).processes)[Int(STALE) + 1] += 1)
    end
    ## A group process waits for no member version: none has a priority yet.
    for e in 1:engine.edges
        (engine.edge_reader[e] == 0 || engine.weak[e]) && continue
        engine.pending[e] = true
        engine.waiting[engine.edge_reader[e]] += 1
    end
    ## The calls of `process` that take an `eager` value run without being asked, as when they were made.
    for c in 1:engine.computations
        engine.state[c] != REMOVED && engine.kind[c] in (PROCESS, GROUP, MEMBER) && engine.value_eager[engine.argument[c]] &&
            want!(engine, c, BACKGROUND_ITEM)
    end
    return engine
end

"""
    query_items(workspace, predicate) -> Vector{String}

The ids of the items whose metadata satisfy `predicate`, a SQL condition on the columns `id`, `label`
and one column for each metadata name, such as `"temperature > 300 AND sample = 'a'"`. A metadata
value is in the column as `StructUtils.lower` gives it: numbers, strings and dates as they are,
vectors element by element, and other values as the named tuple of their fields. A metadata name
whose values have several types, such as an `Int` and a `String`, is a column of text. The query
reads the items as the workspace last published them.
"""
function query_items(workspace::Workspace, predicate::AbstractString)::Vector{String}
    items = workspace.items
    @lock items.querying begin
        version = @atomic items.version
        ## The table is made again only after a publish.
        if items.table === nothing || first(items.table) != version.generation
            numbers = [n for n in 1:length(version.columns.id) if version.columns.version[n] != 0]
            keys = [version.columns.value[n] for n in numbers]
            metadata = [name => Any[column[k] for k in keys] for (name, column) in sort!(collect(version.metadata); by=first)]
            items.table === nothing || close(last(items.table))
            items.table = version.generation => ItemTable(String[version.columns.id[n] for n in numbers],
                String[version.columns.label[n] for n in numbers], metadata)
        end
        return query_items(last(items.table), predicate)
    end
end

"""Return the stable IDs of all values currently published in a workspace, sorted."""
query_items(workspace::Workspace)::Vector{String} = sort!(items(workspace))
