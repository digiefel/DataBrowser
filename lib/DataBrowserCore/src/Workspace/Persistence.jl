# A workspace keeps the tables of its engine ([`Tables.jl`](Tables.md)) in one file, the *catalog*:
# `catalog.jls` in the folder of the workspace, next to `databrowser.toml`. The catalog keeps the
# tables of each project and source that opened in that folder, and the next session of a project on
# a source loads its own: each computation is stale, and computes its
# revision before it runs (see [`Evaluate.jl`](Evaluate.md)). When the revision is the one that the
# catalog saved, the computation is computed, or failed, again without running, and its values come
# from their stores when something needs them. So a source item that did not change is not read
# again, and its items are not processed again, as long as their stores keep them, as a
# `DuckDBStore` does.
#
# The workspace saves its catalog while it runs: a few seconds after the tables change, and again
# when it closes. So a session that ends in any way, even when Julia is killed, loses only the work
# of its last seconds. A result that the catalog saved before it reached its store is computed again
# when something needs it, as a result that its store lost.
#
# The catalog holds only what the engine computes again at a loss: a catalog that cannot be read,
# as after an update of DataBrowser, is deleted, and every computation runs again. The computations
# given to `evaluate` are saved apart: when one of them cannot be read, as when its function is not
# defined in the next session, all of them are left out.

const CATALOG_FILENAME = "catalog.jls"

# The fields of the engine that a new session computes again: the values that it holds, what the
# methods and the code of the project say, the runs of this session, the waits, the priorities and
# the queues.
const UNSAVED = (:held, :process_methods, :code, :signatures, :codes, :execution, :running, :again, :waiting, :changed, :priority, :want, :request,
    :queue, :pending, :marks, :settles, :ready, :demanded, :refreshes, :restates, :moves, :joins, :followed, :old_values, :output_ids, :given_ids,
    :evaluated, :computation, :type_counts, :earlier_hash)

# The workspaces of one folder share its catalog: they write it one at a time.
const CATALOG_LOCK = ReentrantLock()

"""
    save_catalog(workspace) -> Float64

Save the tables of the engine of `workspace` in its catalog, for the next session of its project on
its source, in place of the tables saved for them before. The bookkeeper serializes the tables,
which do not change meanwhile, and the task that calls `save_catalog` writes the file. Return the
seconds that the bookkeeper took. A failure keeps the catalog as it was, with a warning.
"""
function save_catalog(workspace::Workspace)::Float64
    path, took = workspace.cache.catalog, 0.0
    try
        entry = onbookkeeper(workspace) do
            started, engine = time(), workspace.engine
            fields = Any[name in UNSAVED ? nothing : name === :ids ? (engine.ids.to_number, engine.ids.to_id) : getfield(engine, name) for name in fieldnames(Engine)]
            ## A computation given to `evaluate` whose function cannot be written leaves them all out.
            evaluated = try
                io = IOBuffer()
                Serialization.serialize(io, collect(engine.computation))
                take!(io)
            catch
                UInt8[]
            end
            io = IOBuffer()
            Serialization.serialize(io, (; fields, evaluated))
            took = time() - started
            take!(io)
        end
        ## The tables of each project and source stay serialized, so that saving one reads no other.
        @lock CATALOG_LOCK begin
            mkpath(dirname(path))
            catalogs = try
                isfile(path) ? open(Serialization.deserialize, path)::Dict{Tuple{String,String},Vector{UInt8}} : Dict{Tuple{String,String},Vector{UInt8}}()
            catch
                Dict{Tuple{String,String},Vector{UInt8}}()
            end
            catalogs[(project_name(workspace.project), id(workspace.source))] = entry
            open(io -> Serialization.serialize(io, catalogs), path * ".tmp", "w")
            mv(path * ".tmp", path; force=true)
        end
    catch error
        rm(path * ".tmp"; force=true)
        @warn "The catalog of the workspace could not be saved: the next session starts from the one saved before" exception=(error, catch_backtrace())
    end
    return took
end

# The seconds between two saves of the catalog while the tables change, at least.
const SAVE_SECONDS = 5.0

"""
    keep_catalog!(workspace)

Internal. The task that saves the catalog of `workspace` while it runs, until the workspace stops:
`SAVE_SECONDS` after a change, at the latest. While jobs run, a large catalog takes the bookkeeper
longer to serialize, so the next save waits for 20 times as long as the last one took, when that is
longer: saving then holds the bookkeeper for at most 5% of its time. Once no job runs or waits, the
next save waits only `SAVE_SECONDS`.

TODO(perf): each save serializes every table, about 7 µs per item. Saving only the rows that
changed since the last save would make a save cost what changed.
"""
function keep_catalog!(workspace::Workspace)::Nothing
    token = get_token(workspace.cancel_source)
    ## One timer for every look, so that the task notices the end of the workspace within 0.1 s.
    ticks = Timer(0; interval=0.1)
    try
        saved, last, pause = workspace.generation[], time(), SAVE_SECONDS
        while !is_cancellation_requested(token)
            wait(ticks)
            completed, total, _ = @atomic workspace.work
            (workspace.generation[] == saved || time() - last < (completed == total ? SAVE_SECONDS : pause)) && continue
            saved = workspace.generation[]
            took = save_catalog(workspace)
            last, pause = time(), max(SAVE_SECONDS, 20took)
        end
    finally
        close(ticks)
    end
    return nothing
end

"""
    load_catalog(path, project, source) -> Engine

The engine that the catalog at `path` saved for `project` on `source`, with every computation stale
and nothing asked for; a new engine when the catalog has none for them, or cannot be read.
"""
function load_catalog(path::AbstractString, project::AbstractProject, source::AbstractDataSource)::Engine
    fresh = Engine()
    push!(fresh.process_methods, ProcessMethods(project, NoResult))
    isfile(path) || return fresh
    saved = try
        catalogs = open(Serialization.deserialize, path)::Dict{Tuple{String,String},Vector{UInt8}}
        entry = get(catalogs, (project_name(project), id(source)), nothing)
        entry === nothing && return fresh
        found = Serialization.deserialize(IOBuffer(entry))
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
