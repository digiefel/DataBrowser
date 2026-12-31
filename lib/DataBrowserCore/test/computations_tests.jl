@testsetup module ComputationTests

using Test, DataBrowserAPI, DataBrowserCore
using DataBrowserAPI: data
using DataBrowserCache: DuckDBStore, MemoryCache
import DataBrowserCore as DBCore

struct ComputationProject <: AbstractProject
    processes::Base.RefValue{Int}
    store_types::Vector{Type}
end
DataBrowserAPI.eager(::ComputationProject, ::DataBrowserAPI.AbstractDataItem) = true
ComputationProject() = ComputationProject(Ref(0), Type[])
DataBrowserAPI.sources(::ComputationProject) = [ComputationSource()]

# A project store can accept only the type it was configured for.
struct NativeItemStore{T} <: AbstractStore
    values::typeof(MemoryCache())
end
Base.haskey(store::NativeItemStore{T}, ::Type{T}, key::Integer) where {T} = haskey(store.values, T, key)
Base.write(store::NativeItemStore{T}, key::Integer, item::T) where {T} = write(store.values, key, item)
Base.read(store::NativeItemStore{T}, ::Type{T}, keys::AbstractVector) where {T} = read(store.values, T, keys)
Base.delete!(store::NativeItemStore{T}, ::Type{T}, key::Integer) where {T} = delete!(store.values, T, key)
DataBrowserAPI.stored_size(store::NativeItemStore{T}, ::Type{T}, key::Integer) where {T} =
    DataBrowserAPI.stored_size(store.values, T, key)
function DataBrowserAPI.storage(project::ComputationProject, ::Type{T}, _) where {T}
    push!(project.store_types, T)
    return NativeItemStore{T}(MemoryCache())
end
struct ComputationSource <: AbstractDataSource end
struct ComputationFile <: AbstractDataSourceItem end
# `S` is `:read` for what `read` gives, and `:processed` for what `process` gives, so that `process`
# takes only what `read` gives.
struct ComputationItem{S} <: AbstractDataItem
    name::String
    data::NamedTuple{(:signal,),Tuple{Vector{Int}}}
    metadata::Dict{Symbol,Any}
    gain::Float64
end
ComputationItem(name, data, metadata, gain) = ComputationItem{:read}(name, data, metadata, gain)
ComputationItem(name, data, metadata) = ComputationItem(name, data, metadata, 1.0)
DataBrowserAPI.project_name(::ComputationProject) = "computation-graph"
DataBrowserAPI.id(::ComputationSource) = "computation-source"
DataBrowserAPI.label(::ComputationSource) = "computation-source"
DataBrowserAPI.watch_source(::ComputationSource, on_change; cancel_token) = on_change(DataBrowserAPI.SourceChanges([ComputationFile()]; complete=true))
Base.read(::ComputationSource, ids::Vector{String}) = [x == "input" ? ComputationFile() : nothing for x in ids]
DataBrowserAPI.id(::ComputationFile) = "input"
DataBrowserAPI.label(::ComputationFile) = "input"
DataBrowserAPI.fingerprint(::ComputationFile) = 1
DataBrowserAPI.id(value::ComputationItem) = value.name
DataBrowserAPI.data(value::ComputationItem) = value.data
DataBrowserAPI.metadata(value::ComputationItem) = value.metadata
DataBrowserAPI.reconstruct(::Type{T}, id::AbstractString, data, metadata::Dict) where {T<:ComputationItem} =
    T(String(id), data, metadata, 1.0)
DataBrowserAPI.read(::ComputationProject, ::ComputationSource, ::ComputationFile) =
    ComputationItem("sample", (signal=[1, 2, 3],), Dict{Symbol,Any}(:step => "read"))
function DataBrowserAPI.process(project::ComputationProject, value::ComputationItem{:read})
    project.processes[] += 1
    signal = value.data.signal .* 2
    return ComputationItem{:processed}(id(value), (; signal), Dict{Symbol,Any}(:step => "process", :total => sum(signal)), 2.0)
end

struct UncachedComputationProject <: AbstractProject
    project::ComputationProject
end
DataBrowserAPI.eager(::UncachedComputationProject, ::DataBrowserAPI.AbstractDataItem) = true
DataBrowserAPI.project_name(::UncachedComputationProject) = "uncached-computation-graph"
DataBrowserAPI.sources(::UncachedComputationProject) = [ComputationSource()]
DataBrowserAPI.storage(::UncachedComputationProject, ::Type{<:ComputationItem}, _) = nothing
DataBrowserAPI.storage(project::UncachedComputationProject, ::Type{T}, folder) where {T} =
    storage(project.project, T, folder)
DataBrowserAPI.read(project::UncachedComputationProject, source::ComputationSource, file::ComputationFile) =
    read(project.project, source, file)
DataBrowserAPI.process(project::UncachedComputationProject, value::ComputationItem{:read}) =
    process(project.project, value)

struct PolicyProject <: AbstractProject
    project::ComputationProject
    retain::Base.RefValue{Bool}
    source::AbstractDataSource
end
DataBrowserAPI.sources(project::PolicyProject) = [project.source]
DataBrowserAPI.eager(::PolicyProject, ::DataBrowserAPI.AbstractDataItem) = true
struct PolicySource <: AbstractDataSource
    scans::Base.RefValue{Int}
end
DataBrowserAPI.project_name(::PolicyProject) = "type-policy-reopen"
DataBrowserAPI.id(::PolicySource) = "policy-source"
DataBrowserAPI.label(::PolicySource) = "policy-source"
DataBrowserAPI.watch_source(source::PolicySource, on_change; cancel_token) = on_change(DataBrowserAPI.SourceChanges((source.scans[] += 1; [ComputationFile()]); complete=true))
Base.read(::PolicySource, ids::Vector{String}) = read(ComputationSource(), ids)
DataBrowserAPI.storage(project::PolicyProject, ::Type{<:ComputationItem}, _) = project.retain[] ? MemoryCache() : nothing
DataBrowserAPI.read(project::PolicyProject, ::PolicySource, file::ComputationFile) =
    read(project.project, ComputationSource(), file)
DataBrowserAPI.process(project::PolicyProject, value::ComputationItem{:read}) = process(project.project, value)

struct VectorValueProject <: AbstractProject end
DataBrowserAPI.eager(::VectorValueProject, ::DataBrowserAPI.AbstractDataItem) = true
# `S` is `:read` for what `read` gives, and `:processed` for what `process` gives, so that `process`
# takes only what `read` gives.
struct VectorValueItem{S} <: AbstractDataItem
    data::Vector{Float64}
    calibration::Float64
end
VectorValueItem(data, calibration) = VectorValueItem{:read}(data, calibration)
DataBrowserAPI.project_name(::VectorValueProject) = "native-vector"
DataBrowserAPI.sources(::VectorValueProject) = [ComputationSource()]
DataBrowserAPI.id(::VectorValueItem) = "vector"
DataBrowserAPI.data(value::VectorValueItem) = value.data
DataBrowserAPI.read(::VectorValueProject, ::ComputationSource, ::ComputationFile) =
    VectorValueItem([1.0, 2.0, 3.0], 2.5)

failing_fit(item) = error("deliberate fit failure of $(id(item))")

using DataBrowserSources: SourceFile
include("scanned_folder.jl")
struct ReplayProject <: AbstractProject
    source::ScannedFolder
end
ReplayProject(root::String) = ReplayProject(ScannedFolder(root))
DataBrowserAPI.sources(project::ReplayProject) = [project.source]
DataBrowserAPI.eager(::ReplayProject, ::DataBrowserAPI.AbstractDataItem) = true
DataBrowserAPI.project_name(::ReplayProject) = "earlier-call-updates"
DataBrowserAPI.read(::ReplayProject, ::ScannedFolder, file::SourceFile) =
    VectorValueItem(parse.(Float64, split(read(file.filepath, String))), 2.5)
DataBrowserAPI.process(::ReplayProject, value::VectorValueItem{:read}) = VectorValueItem{:processed}(2 .* value.data, value.calibration)

const code_calls = Ref(0)

# A model whose field can hold anything, as a figure or a trained network does.
mutable struct TestModel
    gain::Any
end
const MODEL = TestModel(2)
const model_calls = Ref(0)
predict(x) = (model_calls[] += 1; MODEL.gain * x)
code_increment(value) = (code_calls[] += 1; value + 1)

# A chain A → B → C: `made_b` takes A and returns B, which `used_b` takes. Each function changes
# what it took, or what it returned, after the fact.
const RETURNED_B = Ref{Vector{Int}}()
made_a() = [1, 2, 3]
made_b(a) = (b = a .* 10; a[1] = 0; RETURNED_B[] = b; b)
used_b(b) = (push!(b, 99); length(b))

struct KeptProject <: AbstractProject
    values::String
end
DataBrowserAPI.eager(::KeptProject, ::DataBrowserAPI.AbstractDataItem) = true
DataBrowserAPI.project_name(::KeptProject) = "kept-computations"
DataBrowserAPI.sources(::KeptProject) = [ComputationSource()]
DataBrowserAPI.read(::KeptProject, source::ComputationSource, file::ComputationFile) =
    read(ComputationProject(), source, file)
DataBrowserAPI.process(::KeptProject, value::ComputationItem{:read}) = process(ComputationProject(), value)
DataBrowserAPI.storage(project::KeptProject, ::Type, _) = DuckDBStore(project.values)
const KEPT_CALLS = Threads.Atomic{Int}(0)
kept_total(value) = (Threads.atomic_add!(KEPT_CALLS, 1); sum(data(value).signal))

# Projects whose reads give different items, with one file for the results of all of them.
struct SharingProject <: AbstractProject
    name::String
    values::String
end
DataBrowserAPI.project_name(project::SharingProject) = project.name
DataBrowserAPI.sources(::SharingProject) = [ComputationSource()]
DataBrowserAPI.read(project::SharingProject, ::ComputationSource, ::ComputationFile) =
    ComputationItem("sample", (signal=[length(project.name)],), Dict{Symbol,Any}())
DataBrowserAPI.storage(project::SharingProject, ::Type, _) = DuckDBStore(project.values)

const EQUAL_INPUTS = Threads.Atomic{Int}(0)
const EQUAL_READERS = Threads.Atomic{Int}(0)
equal_input(value) = (Threads.atomic_add!(EQUAL_INPUTS, 1); value)
equal_reader(value) = (Threads.atomic_add!(EQUAL_READERS, 1); 2value)

# A store that refuses each result while `refuse` is set.
struct RefusingStore <: AbstractStore
    refuse::Base.RefValue{Bool}
    values::typeof(MemoryCache())
end
Base.write(store::RefusingStore, key::Integer, value) =
    store.refuse[] ? error("the store refuses $key") : write(store.values, key, value)
Base.haskey(store::RefusingStore, ::Type{T}, key::Integer) where {T} = haskey(store.values, T, key)
Base.read(store::RefusingStore, ::Type{T}, keys::AbstractVector) where {T} = read(store.values, T, keys)
Base.delete!(store::RefusingStore, ::Type{T}, key::Integer) where {T} = delete!(store.values, T, key)
struct RefusingProject <: AbstractProject
    store::RefusingStore
end
DataBrowserAPI.project_name(::RefusingProject) = "refusing-store"
DataBrowserAPI.sources(::RefusingProject) = [ComputationSource()]
DataBrowserAPI.read(::RefusingProject, source::ComputationSource, file::ComputationFile) =
    read(ComputationProject(), source, file)
DataBrowserAPI.process(::RefusingProject, value::ComputationItem{:read}) = process(ComputationProject(), value)
# The store refuses the results of `process`: the item of the read stays, and its processed value fails.
DataBrowserAPI.storage(project::RefusingProject, ::Type{ComputationItem{:processed}}, _) = project.store

# A store that saves each value in 1 ms, much more slowly than the source items are read.
struct SlowStore <: AbstractStore
    written::Threads.Atomic{Int}
    values::typeof(MemoryCache())
end
function Base.write(store::SlowStore, key::Integer, value)
    sleep(0.001)
    write(store.values, key, value)
    Threads.atomic_add!(store.written, 1)
    return nothing
end
Base.haskey(store::SlowStore, ::Type{T}, key::Integer) where {T} = haskey(store.values, T, key)
Base.read(store::SlowStore, ::Type{T}, keys::AbstractVector) where {T} = read(store.values, T, keys)
Base.delete!(store::SlowStore, ::Type{T}, key::Integer) where {T} = delete!(store.values, T, key)
struct SlowStoreProject <: AbstractProject
    store::SlowStore
    reads::Threads.Atomic{Int}
    # The most values that were read and not yet saved at once.
    ahead::Threads.Atomic{Int}
end
struct ManyFiles <: AbstractDataSource end
struct ManyFile <: AbstractDataSourceItem
    n::Int
end
DataBrowserAPI.project_name(::SlowStoreProject) = "slow-store"
DataBrowserAPI.sources(::SlowStoreProject) = [ManyFiles()]
DataBrowserAPI.id(::ManyFiles) = "many-files"
DataBrowserAPI.label(::ManyFiles) = "many-files"
DataBrowserAPI.watch_source(::ManyFiles, on_change; cancel_token) =
    on_change(DataBrowserAPI.SourceChanges([ManyFile(n) for n in 1:2000]; complete=true))
DataBrowserAPI.id(file::ManyFile) = "f$(file.n)"
DataBrowserAPI.label(file::ManyFile) = "f$(file.n)"
DataBrowserAPI.fingerprint(::ManyFile) = 1
function DataBrowserAPI.read(project::SlowStoreProject, ::ManyFiles, file::ManyFile)
    read = Threads.atomic_add!(project.reads, 1) + 1
    Threads.atomic_max!(project.ahead, read - project.store.written[])
    return ComputationItem("f$(file.n)", (signal=[file.n],), Dict{Symbol,Any}())
end
DataBrowserAPI.storage(project::SlowStoreProject, ::Type, _) = project.store

# A workspace keeps its catalog and its settings in the folder of the active environment. A test
# that needs them of its own makes a temporary folder the active environment, then this one again.
const ENVIRONMENT = Base.active_project()
# The projects of these tests save only in a folder that a test made for them.
DataBrowserAPI.config(::Union{
        ComputationProject, UncachedComputationProject, PolicyProject, VectorValueProject,
        ReplayProject, KeptProject, SharingProject, RefusingProject, SlowStoreProject}) =
    ProjectConfig(save=Base.active_project() != ENVIRONMENT)

export model_calls, predict, ENVIRONMENT, DBCore, ComputationItem, ComputationProject, DataBrowserAPI, EQUAL_INPUTS, EQUAL_READERS, KEPT_CALLS, KeptProject, MemoryCache, PolicyProject, PolicySource, RETURNED_B, RefusingProject, RefusingStore, ReplayProject, SharingProject, SlowStore, SlowStoreProject, UncachedComputationProject, scan!, VectorValueItem, VectorValueProject, code_calls, code_increment, data, equal_input, equal_reader, failing_fit, id, kept_total, made_a, made_b, metadata, process, used_b

end

@testitem "ordinary computations retain their inputs and pass native values" setup=[ComputationTests] begin
    first = Computation(+, 2, 3)
    second = Computation((x; scale) -> scale * x, first; scale=4)
    @test evaluate(second) == 20
    @test only(inputs(second)) === first
    @test isempty(inputs(first))
    @test evaluate(Computation(identity, [first, second])) == [5, 20]
    @test evaluate(Computation(identity, Computation(_ -> nothing, 1))) === nothing
    values = [1, 2, 3]
    @test evaluate(Computation(identity, values)) === values
end

@testitem "native item type chooses caching for scheduled work and replay" setup=[ComputationTests] begin
    for cached in (true, false)
        counter = ComputationProject()
        project = cached ? counter : UncachedComputationProject(counter)
        workspace = DBCore.open_workspace(project)
        try
            DBCore.wait_workspace_idle!(workspace)
            step = computation(workspace, "sample")
            before = counter.processes[]
            previous_execution = last_execution(workspace, step)
            @test previous_execution isa ComputationExecution
            @test previous_execution.succeeded
            @test previous_execution.duration >= 0
            @test last_execution(workspace, step) === previous_execution
            @test counter.processes[] == before
            first = evaluate(workspace, step)
            @test first.gain == 2.0
            first.data.signal[1] = 99
            first.metadata[:step] = "changed by caller"
            second = evaluate(workspace, step)
            @test second isa ComputationItem
            @test second.data.signal == [2, 4, 6]
            @test second.metadata[:step] == "process"
            @test second.gain == 2.0
            current_execution = last_execution(workspace, step)
            @test current_execution.finished_at >= previous_execution.finished_at
            @test (current_execution === previous_execution) == cached
            # Without a store, the value is made again, once for calls that follow each other at once.
            @test cached ? counter.processes[] == before : counter.processes[] > before
            before = counter.processes[]
            shown = workspace.items["sample"]
            shown.data.signal[1] = 123
            @test workspace.items["sample"].data.signal == [2, 4, 6]
            # Without a store, the value is made again, once for calls that follow each other at once.
            @test cached ? counter.processes[] == before : counter.processes[] > before
        finally
            DBCore.close_workspace!(workspace)
        end
    end
end

@testitem "disabling type storage also bypasses an earlier persisted payload" setup=[ComputationTests] begin
    mktempdir() do depot
        Base.set_active_project(joinpath(depot, "Project.toml"))
        try
            source = PolicySource(Ref(0))
            project = PolicyProject(ComputationProject(), Ref(true), source)
            for retain in (true, false)
                project.retain[] = retain
                before = project.project.processes[]
                workspace = DBCore.open_workspace(project)
                try
                    DBCore.wait_workspace_idle!(workspace)
                    @test workspace.items["sample"].data.signal == [2, 4, 6]
                    # Calls that follow each other at once share one computation, so wait for the
                    # workspace to drop the value first.
                    DBCore.wait_workspace_idle!(workspace)
                    before = project.project.processes[]
                    workspace.items[["sample"]]
                    @test project.project.processes[] == before + (retain ? 0 : 1)
                finally
                    DBCore.close_workspace!(workspace)
                end
            end
            @test source.scans[] == 2
        finally
            Base.set_active_project(ENVIRONMENT)
        end
    end
end

@testitem "native vectors do not require a table payload encoding or reconstruction" setup=[ComputationTests] begin
    workspace = DBCore.open_workspace(VectorValueProject())
    try
        DBCore.wait_workspace_idle!(workspace)
        value = workspace.items["vector"]
        @test value isa VectorValueItem
        @test value.calibration == 2.5
        value.data[1] = 99
        @test workspace.items["vector"].data == [1.0, 2.0, 3.0]
    finally
        DBCore.close_workspace!(workspace)
    end
end

@testitem "project and interactive work share traversable computations" setup=[ComputationTests] begin
    workspace = DBCore.open_workspace(ComputationProject())
    try
        DBCore.wait_workspace_idle!(workspace)
        processed = computation(workspace, "sample")
        # The item's value is the processed item, and its graph reaches the read of its source item.
        @test processed.f === DataBrowserAPI.process
        pending = Computation[processed]
        ancestors = Computation[]
        while !isempty(pending)
            node = pop!(pending)
            node in ancestors && continue
            push!(ancestors, node)
            append!(pending, inputs(node))
        end
        reader = only(filter(node -> node.f === DataBrowserAPI.read, ancestors))
        @test data(evaluate(workspace, reader)).signal == [1, 2, 3]
        @test data(evaluate(workspace, processed)).signal == [2, 4, 6]
        latest = evaluate(workspace, computation(workspace, "sample"))
        @test latest isa ComputationItem
        @test id(latest) == "sample"
        @test latest.data.signal == [2, 4, 6]
        @test metadata(latest)[:total] == 12
        # An ordinary computation can consume any earlier call, without an adapter for each kind of call.
        @test evaluate(workspace, Computation(item -> sum(data(item).signal), reader)) == 6
        # Changing an evaluated cached result leaves the retained value available for replay.
        raw = evaluate(workspace, processed)
        raw.data.signal[1] = 99
        @test evaluate(workspace, processed).data.signal == [2, 4, 6]
    finally
        DBCore.close_workspace!(workspace)
    end
end

@testitem "execution information includes failures without replaying them" setup=[ComputationTests] begin
    workspace = DBCore.open_workspace(ComputationProject())
    try
        DBCore.wait_workspace_idle!(workspace)
        value = Computation(error, "deliberate execution failure")
        @test last_execution(workspace, value) === nothing
        @test_throws ErrorException evaluate(workspace, value)
        execution = last_execution(workspace, value)
        @test execution isa ComputationExecution
        @test !execution.succeeded
        @test execution.duration >= 0
        @test last_execution(workspace, value) === execution
        # The message of a failed computation names the items among its arguments by their ids.
        item = workspace.items["sample"]
        message = try evaluate(workspace, Computation(failing_fit, item)); "" catch error; sprint(showerror, error) end
        @test occursin("failing_fit(\"sample\")", message)
    finally
        DBCore.close_workspace!(workspace)
    end
end

@testitem "pipeline computations compose without replaying retained inputs" setup=[ComputationTests] begin
    project = ComputationProject()
    workspace = DBCore.open_workspace(project)
    try
        DBCore.wait_workspace_idle!(workspace)
        before = project.processes[]
        process_step = computation(workspace, "sample")
        @test project.processes[] == before
        info = cache_info(workspace, process_step)
        @test info.cached
        @test info.bytes > 0
        alias = Computation(identity, process_step)
        @test evaluate(workspace, alias).data.signal == [2, 4, 6]
        @test project.processes[] == before
        @test cache_info(workspace, process_step) == info
    finally
        DBCore.close_workspace!(workspace)
    end
end

@testitem "an exposed earlier call follows source changes through the call that gives it" setup=[ComputationTests] begin
    mktempdir() do root
        path = joinpath(root, "signal.dat")
        write(path, "1 2")
        workspace = DBCore.open_workspace(ReplayProject(root))
        try
            DBCore.wait_workspace_idle!(workspace)
            step = computation(workspace, "vector")
            while !isempty(inputs(step))
                step = only(inputs(step))
            end
            @test step.f === read
            @test evaluate(workspace, step).data == [1.0, 2.0]
            write(path, "3 4")
            scan!(only(workspace.sources).source)
            DBCore.wait_workspace_idle!(workspace)
            @test workspace.items["vector"].data == [6.0, 8.0]
            @test evaluate(workspace, step).data == [3.0, 4.0]
        finally
            DBCore.close_workspace!(workspace)
        end
    end
end

@testitem "evaluating a new computation caches its result" setup=[ComputationTests] begin
    workspace = DBCore.open_workspace(ComputationProject())
    try
        DBCore.wait_workspace_idle!(workspace)
        count = Ref(0)
        increment = x -> (count[] += 1; only(x) + 1)
        value = Computation(increment, [4])
        @test evaluate(workspace, value) == 5
        # An equal computation, built with another vector, finds the same result.
        @test evaluate(workspace, Computation(increment, [4])) == 5
        @test count[] == 1
        @test cache_info(workspace, value).cached
        @test last_execution(workspace, value).succeeded
    finally
        DBCore.close_workspace!(workspace)
    end
end

@testitem "a computation whose function evaluates others does not hold its worker while it waits" setup=[ComputationTests] begin
    workspace = DBCore.open_workspace(ComputationProject())
    try
        DBCore.wait_workspace_idle!(workspace)
        # A chain of computations, each of which waits for the next, is longer than the number of
        # workers: each wait runs the next computation on its own task, as a recursive call.
        workers = length(workspace.workers)
        depth = 2 * workers + 2
        step = n -> n == 0 ? 0 : evaluate(workspace, Computation(step, n - 1)) + 1
        result = Threads.@spawn evaluate(workspace, Computation(step, depth))
        @test timedwait(() -> istaskdone(result), 60) == :ok
        @test fetch(result) == depth
        # No worker was added for the waits.
        @test length(workspace.workers) == workers
    finally
        DBCore.close_workspace!(workspace)
    end
end

@testitem "the first call of a function leaves the interactive thread to the windows" setup=[ComputationTests] begin
    using .ComputationTests: ComputationProject, DBCore
    using DataBrowserCore

    ## The threads that called the function, which takes long to compile at its first call.
    const POOLS = Symbol[]
    pool(value::Int) = (push!(POOLS, Threads.threadpool()); value)
    workspace = DBCore.open_workspace(ComputationProject())
    try
        @test [evaluate(workspace, Computation(pool, n)) for n in 1:3] == [1, 2, 3]
        @test first(POOLS) == :default
    finally
        DBCore.close_workspace!(workspace)
    end
end

@testitem "a computation follows changes to its inputs" setup=[ComputationTests] begin
    mktempdir() do root
        path = joinpath(root, "signal.dat")
        write(path, "1 2")
        workspace = DBCore.open_workspace(ReplayProject(root))
        try
            DBCore.wait_workspace_idle!(workspace)
            source = computation(workspace, "vector")
            value = Computation(item -> sum(item.data), source)
            @test evaluate(workspace, value) == 6.0
            write(path, "3 4")
            scan!(only(workspace.sources).source)
            DBCore.wait_workspace_idle!(workspace)
            @test evaluate(workspace, value) == 14.0
        finally
            DBCore.close_workspace!(workspace)
        end
    end
end

@testitem "a computation follows changes to the items inside its vectors and tuples" setup=[ComputationTests] begin
    mktempdir() do root
        path = joinpath(root, "signal.dat")
        write(path, "1 2")
        workspace = DBCore.open_workspace(ReplayProject(root))
        try
            DBCore.wait_workspace_idle!(workspace)
            item = workspace["items/vector"]
            first_item(x::Union{Tuple,AbstractVector}) = first_item(first(x))
            first_item(x) = x
            total(x) = sum(first_item(x).data)
            arguments = [[item], (item, 1), Any[item, 1], [(item, 1)], [[item]], ([item],)]
            @test all(x -> evaluate(workspace, Computation(total, x)) == 6.0, arguments)
            write(path, "3 4")
            scan!(only(workspace.sources).source)
            DBCore.wait_workspace_idle!(workspace)
            @test all(x -> evaluate(workspace, Computation(total, x)) == 14.0, arguments)
        finally
            DBCore.close_workspace!(workspace)
        end
    end
end

@testitem "a computation is computed again when its code changes, and only then" setup=[ComputationTests] begin
    workspace = DBCore.open_workspace(ComputationProject())
    try
        DBCore.wait_workspace_idle!(workspace)
        value = Computation(code_increment, 4)
        @test evaluate(workspace, value) == 5
        @eval ComputationTests unrelated_definition() = 1
        @test evaluate(workspace, value) == 5
        @test code_calls[] == 1
        @eval ComputationTests code_increment(value) = (code_calls[] += 1; value + 2)
        @test evaluate(workspace, value) == 6
    finally
        DBCore.close_workspace!(workspace)
    end
end

@testitem "a computation is computed again when a global model that it reads is defined again" setup=[ComputationTests] begin
    workspace = DBCore.open_workspace(ComputationProject())
    try
        DBCore.wait_workspace_idle!(workspace)
        value = Computation(predict, 5)
        @test evaluate(workspace, value) == 10
        @eval ComputationTests another_definition() = 1
        @test evaluate(workspace, value) == 10
        @test model_calls[] == 1
        @eval ComputationTests const MODEL = TestModel(3)
        @test evaluate(workspace, value) == 15
        @eval ComputationTests const MODEL = TestModel(4)
        @test evaluate(workspace, value) == 20
    finally
        DBCore.close_workspace!(workspace)
    end
end

@testitem "a value that went through a store never changes" setup=[ComputationTests] begin
    workspace = DBCore.open_workspace(ComputationProject())
    try
        DBCore.wait_workspace_idle!(workspace)
        a = Computation(made_a)
        b = Computation(made_b, a)
        c = Computation(used_b, b)
        @test evaluate(workspace, c) == 4
        # `made_b` changed A, `used_b` changed B, and `made_b` changes B after returning it.
        push!(RETURNED_B[], 7)
        @test evaluate(workspace, Computation(copy, a)) == [1, 2, 3]
        @test evaluate(workspace, Computation(copy, b)) == [10, 20, 30]
        # A script that changes a result it got changes nothing else.
        push!(evaluate(workspace, b), 8)
        @test evaluate(workspace, b) == [10, 20, 30]
        # When the code of `used_b` changes, it runs again on B as `made_b` returned it.
        @eval ComputationTests used_b(b) = length(b)
        @test evaluate(workspace, c) == 3
        # When the code of `made_b` changes, `used_b` runs again on the new B.
        @eval ComputationTests made_b(a) = a .* 10 .+ 1
        @test evaluate(workspace, Computation(copy, b)) == [11, 21, 31]
        @test evaluate(workspace, c) == 3
        @test evaluate(workspace, Computation(copy, a)) == [1, 2, 3]
    finally
        DBCore.close_workspace!(workspace)
    end
end

@testitem "a computation result kept on disk is not computed again after a reopen" setup=[ComputationTests] begin
    mktempdir() do depot
        Base.set_active_project(joinpath(depot, "Project.toml"))
        try
            project = KeptProject(joinpath(depot, "values.duckdb"))
            for _ in 1:2
                workspace = DBCore.open_workspace(project)
                try
                    DBCore.wait_workspace_idle!(workspace)
                    @test evaluate(workspace, Computation(kept_total, computation(workspace, "sample"))) == 12
                finally
                    DBCore.close_workspace!(workspace)
                end
            end
            @test KEPT_CALLS[] == 1
        finally
            Base.set_active_project(ENVIRONMENT)
        end
    end
end

@testitem "workspaces that share the file of their results each get their own results" setup=[ComputationTests] begin
    mktempdir() do depot
        Base.set_active_project(joinpath(depot, "Project.toml"))
        try
            for name in ("one", "three", "one")
                workspace = DBCore.open_workspace(SharingProject(name, joinpath(depot, "values.duckdb")))
                try
                    DBCore.wait_workspace_idle!(workspace)
                    @test workspace.items["sample"].data.signal == [length(name)]
                finally
                    DBCore.close_workspace!(workspace)
                end
            end
        finally
            Base.set_active_project(ENVIRONMENT)
        end
    end
end

@testitem "a computation whose input gives an equal result after a code change is not computed again" setup=[ComputationTests] begin
    mktempdir() do depot
        Base.set_active_project(joinpath(depot, "Project.toml"))
        try
            project = KeptProject(joinpath(depot, "values.duckdb"))
            for _ in 1:2
                workspace = DBCore.open_workspace(project)
                try
                    DBCore.wait_workspace_idle!(workspace)
                    value = Computation(equal_reader, Computation(equal_input, 4))
                    @test evaluate(workspace, value) == 8
                    @eval ComputationTests equal_input(value) = (Threads.atomic_add!(EQUAL_INPUTS, 1); value + 0)
                    @test evaluate(workspace, value) == 8
                finally
                    DBCore.close_workspace!(workspace)
                end
            end
            # The input runs again after the code change, in the first session only.
            @test EQUAL_INPUTS[] == 2
            @test EQUAL_READERS[] == 1
        finally
            Base.set_active_project(ENVIRONMENT)
        end
    end
end

@testitem "a result that its store refuses fails its item until the next opening" setup=[ComputationTests] begin
    mktempdir() do depot
        Base.set_active_project(joinpath(depot, "Project.toml"))
        try
            project = RefusingProject(RefusingStore(Ref(true), MemoryCache()))
            workspace = DBCore.open_workspace(project)
            try
                DBCore.wait_workspace_idle!(workspace)
                @test_throws ErrorException workspace.items[["sample"]]
            finally
                DBCore.close_workspace!(workspace)
            end
            project.store.refuse[] = false
            workspace = DBCore.open_workspace(project)
            try
                DBCore.wait_workspace_idle!(workspace)
                @test workspace.items["sample"].data.signal == [2, 4, 6]
            finally
                DBCore.close_workspace!(workspace)
            end
        finally
            Base.set_active_project(ENVIRONMENT)
        end
    end
end

@testitem "a store that saves slowly holds back the reads, so that few values wait for it" setup=[ComputationTests] begin
    mktempdir() do depot
        Base.set_active_project(joinpath(depot, "Project.toml"))
        try
            project = SlowStoreProject(SlowStore(Threads.Atomic{Int}(0), MemoryCache()), Threads.Atomic{Int}(0), Threads.Atomic{Int}(0))
            workspace = DBCore.open_workspace(project)
            try
                DBCore.wait_workspace_idle!(workspace; timeout=60)
                @test workspace.items["f2000"].data.signal == [2000]
                @test project.ahead[] < 1000
            finally
                DBCore.close_workspace!(workspace)
            end
        finally
            Base.set_active_project(ENVIRONMENT)
        end
    end
end
