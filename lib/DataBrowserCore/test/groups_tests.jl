@testsetup module GroupTests

using Test, DataBrowserCore, DataBrowserSources
using DataBrowserCache: DuckDBStore
import DataBrowserAPI as API
import DataBrowserCore as DBCore
import Tables
import DataBrowserAPI
include("scanned_folder.jl")

struct GroupProject <: API.AbstractProject
    # The file that keeps the readings across openings.
    values::String
    source::ScannedFolder
end
GroupProject(values::String, root::String) = GroupProject(values, ScannedFolder(root))
API.sources(project::GroupProject) = [project.source]
API.eager(::GroupProject, ::API.AbstractDataItem) = true
API.project_name(::GroupProject) = "groups"

# A file holds a name and one number on each line.
struct Reading <: API.AbstractDataItem
    name::String
    data::NamedTuple{(:value,),Tuple{Vector{Float64}}}
    metadata::Dict{Symbol,Any}
end
API.id(reading::Reading) = reading.name
API.data(reading::Reading) = reading.data
API.metadata(reading::Reading) = reading.metadata
API.reconstruct(::Type{Reading}, name::AbstractString, data, metadata::Dict) = Reading(String(name), data, metadata)
API.storage(project::GroupProject, ::Type{Reading}, _) = DuckDBStore(project.values)

# A file of several readings is a group that lists them.
struct ReadingFile <: API.AbstractGroup
    name::String
    members::Vector{String}
end
API.id(file::ReadingFile) = file.name
API.members(file::ReadingFile) = file.members
API.data(::ReadingFile) = nothing

const READS = Threads.Atomic{Int}(0)
function API.read(::GroupProject, ::ScannedFolder, file::SourceFile)
    Threads.atomic_add!(READS, 1)
    ## A file of another kind, such as a note, gives no readings. A file of one line gives a reading
    ## with the id of the file, and a file of several lines a reading for each line, named in the
    ## line, and the group of the file that lists them.
    endswith(file.filename, ".dat") || return Reading[]
    lines = split.(eachline(file.filepath))
    reading(name, value) = Reading(name, (value=[parse(Float64, value)],), Dict{Symbol,Any}())
    length(lines) == 1 && return reading(API.id(file), last(only(lines)))
    readings = [reading(name, value) for (name, value) in lines]
    return API.AbstractDataItem[readings; ReadingFile(API.id(file), API.id.(readings))]
end

# A folder is a group of the files and folders in it, and its `process` gives it the total of the
# readings below it.
struct Folder <: API.AbstractGroup
    name::String
    members::Vector{String}
    total::Union{Nothing,Float64}
end
API.id(folder::Folder) = folder.name
API.members(folder::Folder) = folder.members
API.data(::Folder) = nothing
API.metadata(folder::Folder) = folder.total === nothing ? Dict{Symbol,Any}() : Dict{Symbol,Any}(:total => folder.total)
API.read(::GroupProject, source::ScannedFolder, folder::SourceDirectory) =
    Folder(API.id(folder), API.id.(API.members(source, folder)), nothing)

# The total of the readings of the whole source.
struct Total <: API.AbstractGroup
    name::String
    members::Vector{String}
    total::Float64
end
API.id(total::Total) = total.name
API.members(total::Total) = total.members
API.data(::Total) = nothing
API.metadata(total::Total) = Dict{Symbol,Any}(:total => total.total)

total_scale() = 1
const GROUP_PROCESSES = Threads.Atomic{Int}(0)
# The process of a folder as read starts, and waits until `FOLDER_GATE` opens.
const FOLDER_RUNS = Threads.Atomic{Int}(0)
const FOLDER_GATE = Ref(Base.Event())
notify(FOLDER_GATE[])
# Notified when a process of a folder as read starts.
const FOLDER_STARTED = Threads.Condition()
folder_runs_reach(n) = @lock FOLDER_STARTED (while FOLDER_RUNS[] < n; wait(FOLDER_STARTED); end)
sum_of(readings) = total_scale() * sum(only(API.data(r).value) for r in readings; init=0.0)
function API.process(::GroupProject, folder::Folder, readings::AbstractVector{Reading})
    Threads.atomic_add!(GROUP_PROCESSES, 1)
    if folder.total === nothing
        @lock FOLDER_STARTED (Threads.atomic_add!(FOLDER_RUNS, 1); notify(FOLDER_STARTED))
        wait(FOLDER_GATE[])
    end
    return Folder(folder.name, folder.members, sum_of(readings))
end
function API.process(::GroupProject, source::API.SourceGroup, readings::AbstractVector{Reading})
    Threads.atomic_add!(GROUP_PROCESSES, 1)
    return Total(API.id(source), API.members(source), sum_of(readings))
end

# Each reading's share of the total of the source.
const MEMBER_PROCESSES = Threads.Atomic{Int}(0)
function API.process(::GroupProject, reading::Reading, total::Total)
    Threads.atomic_add!(MEMBER_PROCESSES, 1)
    return Reading(reading.name, reading.data,
        merge(reading.metadata, Dict{Symbol,Any}(:share => only(reading.data.value) / total.total)))
end

# Two files in the folder "run", and beside it one more and a note.
function write_files(root)
    mkpath(joinpath(root, "run"))
    write(joinpath(root, "run", "a.dat"), "a 1")
    write(joinpath(root, "run", "b.dat"), "b 3")
    write(joinpath(root, "c.dat"), "c 4")
    write(joinpath(root, "notes.txt"), "measured at 300 K")
end

# `f(workspace)` for a workspace of the files in `root`, with its cache and readings in `depot`.
function in_workspace(f, root, depot)
    Base.set_active_project(joinpath(depot, "Project.toml"))
    ws = open_workspace(GroupProject(joinpath(depot, "values.duckdb"), root))
    try
        wait_workspace_idle!(ws; timeout=20)
        f(ws)
    finally
        close_workspace!(ws)
        Base.set_active_project(ENVIRONMENT)
    end
end

total(ws, x) = get(DBCore.metadata(ws, x), :total, nothing)
# Report the files of the source of `ws` as they are now, and wait until the workspace has done the work.
changed(ws) = (scan!(only(ws.sources).source); wait_workspace_idle!(ws; timeout=20))
# The id of the source group of the workspace.
whole(ws) = API.id(only(ws.sources).source)
share(ws, x) = get(DBCore.metadata(ws, x), :share, nothing)
# The ids that the SQL statement `sql` finds in the tables of the items.
found(ws, sql) = DBCore.query(ws, sql).id

# The readings of this project have no store, so their data stays in the cache only until the group has it.
struct UnstoredProject <: API.AbstractProject
    source::ScannedFolder
end
UnstoredProject(root::String) = UnstoredProject(ScannedFolder(root))
API.sources(project::UnstoredProject) = [project.source]
API.project_name(::UnstoredProject) = "unstored"
API.eager(::UnstoredProject, ::ReadingFile) = true
API.storage(::UnstoredProject, ::Type{Reading}, _) = nothing
API.read(::UnstoredProject, source::ScannedFolder, file::SourceFile) = API.read(GroupProject("", source), source, file)
API.process(::UnstoredProject, file::ReadingFile, readings::AbstractVector{Reading}) =
    Total(API.id(file), API.members(file), sum_of(readings))

# A project whose calls of `process` conflict: `ROUND` chooses the conflict.
struct ConflictProject <: API.AbstractProject
    values::String
    root::String
end
API.sources(project::ConflictProject) = [DirectorySource(project.root)]
API.eager(::ConflictProject, ::API.AbstractDataItem) = true
API.project_name(::ConflictProject) = "conflicts"
API.storage(project::ConflictProject, ::Type{Reading}, _) = DuckDBStore(project.values)
API.read(::ConflictProject, ::DirectorySource, file::SourceFile) =
    Reading(API.id(file), (value=[parse(Float64, read(file.filepath, String))],), Dict{Symbol,Any}())
API.read(::ConflictProject, source::DirectorySource, folder::SourceDirectory) =
    Folder(API.id(folder), API.id.(API.members(source, folder)), nothing)

# A later version of a reading that no method takes, so that its chain of versions ends.
struct Scaled <: API.AbstractDataItem
    name::String
    data::Float64
end
API.id(scaled::Scaled) = scaled.name
API.data(scaled::Scaled) = scaled.data
API.metadata(::Scaled) = Dict{Symbol,Any}()

const ROUND = Ref(false)
const ROUNDS = Threads.Atomic{Int}(0)
# Without `ROUND`, two methods take a reading and give a later version of it: a tie. With `ROUND`,
# the process of the folder and the process of its members take each other's results.
API.process(::ConflictProject, reading::Reading) = ROUND[] ? Reading[] : Scaled(reading.name, 2 * only(reading.data.value))
function API.process(::ConflictProject, reading::Reading, folder::Folder)
    ROUND[] || return Scaled(reading.name, 3 * only(reading.data.value))
    return Reading(reading.name, (value=[only(reading.data.value) + something(folder.total, 0.0)],), reading.metadata)
end
function API.process(::ConflictProject, folder::Folder, readings::AbstractVector{Reading})
    Threads.atomic_add!(ROUNDS, 1)
    return Folder(folder.name, folder.members, sum(only(r.data.value) for r in readings; init=0.0))
end

function conflict_workspace(f, round)
    ROUND[] = round
    Base.CoreLogging.with_logger(Base.CoreLogging.NullLogger()) do; mktempdir() do dir
        root, depot = mkpath(joinpath(dir, "files", "run")), mkpath(joinpath(dir, "depot"))
        write(joinpath(root, "a.dat"), "1")
        Base.set_active_project(joinpath(depot, "Project.toml"))
        ws = open_workspace(ConflictProject(joinpath(depot, "values.duckdb"), dirname(root)))
        try
            wait_workspace_idle!(ws; timeout=20)
            f(ws)
        finally
            close_workspace!(ws)
            Base.set_active_project(ENVIRONMENT)
        end
    end; end
end

# A workspace keeps its catalog and its settings in the folder of the active environment. A test
# that needs them of its own makes a temporary folder the active environment, then this one again.
const ENVIRONMENT = Base.active_project()
# The projects of these tests save only in a folder that a test made for them.
API.config(::Union{GroupProject, UnstoredProject, ConflictProject}) =
    ProjectConfig(save=Base.active_project() != ENVIRONMENT)

export ENVIRONMENT, API, FOLDER_GATE, FOLDER_RUNS, changed, folder_runs_reach, scan!, GROUP_PROCESSES, MEMBER_PROCESSES, READS, ROUNDS, UnstoredProject, DBCore, conflict_workspace, found, in_workspace, share, total, total_scale, whole, write_files

end

@testitem "folders and the source are groups whose group and member processes follow their files" setup=[GroupTests] begin
    mktempdir() do dir
        root, depot = mkpath(joinpath(dir, "files")), mkpath(joinpath(dir, "depot"))
        write_files(root)
        in_workspace(root, depot) do ws
            @test Set(DBCore.items(ws)) == Set([whole(ws), "files/run/a.dat", "files/run/b.dat", "files/c.dat", "files/run"])
            @test found(ws, "SELECT id FROM items WHERE id NOT IN (SELECT member_id FROM members)") == [whole(ws)]
            # The folder holds the readings of the files in it.
            @test found(ws, "SELECT member_id AS id FROM members WHERE group_id = 'files/run' ORDER BY id") == ["files/run/a.dat", "files/run/b.dat"]
            @test total(ws, whole(ws)) == 8 && total(ws, "files/run") == 4
            @test share(ws, "files/run/a.dat") == 0.125 && share(ws, "files/c.dat") == 0.5

            write(joinpath(root, "run", "a.dat"), "a 9")
            changed(ws)
            @test share(ws, "files/run/b.dat") == 0.1875 && share(ws, "files/c.dat") == 0.25
            @test total(ws, whole(ws)) == 16 && total(ws, "files/run") == 12

            # A file that comes and a file that goes change the totals of the groups that hold them.
            write(joinpath(root, "run", "d.dat"), "d 2")
            rm(joinpath(root, "run", "a.dat"))
            changed(ws)
            @test total(ws, "files/run") == 5
            @test total(ws, whole(ws)) == 9
        end
    end
end

@testitem "a group process whose members change while it runs runs once more after it" setup=[GroupTests] begin
    mktempdir() do dir
        root, depot = mkpath(joinpath(dir, "files")), mkpath(joinpath(dir, "depot"))
        write_files(root)
        in_workspace(root, depot) do ws
            FOLDER_GATE[] = Base.Event()
            runs = FOLDER_RUNS[]
            try
                write(joinpath(root, "run", "a.dat"), "a 2")
                scan!(only(ws.sources).source)
                folder_runs_reach(runs + 1)
                # Three changes of its members while it runs.
                for (file, line) in (("b.dat", "b 6"), ("a.dat", "a 7"), ("b.dat", "b 8"))
                    write(joinpath(root, "run", file), line)
                    scan!(only(ws.sources).source)
                end
            finally
                notify(FOLDER_GATE[])
            end
            wait_workspace_idle!(ws; timeout=20)
            @test share(ws, "files/run/a.dat") == 7 / 19 && share(ws, "files/run/b.dat") == 8 / 19
            @test FOLDER_RUNS[] == runs + 2
            @test total(ws, "files/run") == 15 * total_scale()
        end
    end
end

@testitem "one read gives the data of all the items of a group, for its process and again later" setup=[GroupTests] begin
    mktempdir() do dir
        write(joinpath(mkpath(joinpath(dir, "files")), "a.dat"), "a 1\nb 2\nc 3\nd 4")
        reads = READS[]
        ws = open_workspace(UnstoredProject(joinpath(dir, "files")))
        try
            wait_workspace_idle!(ws; timeout=20)
            @test total(ws, "files/a.dat") == 10
            # The group takes the data of its members before the data leaves the cache.
            @test READS[] == reads + 1
            # One more read gives the data of all the items again.
            @test [only(item.data.value) for item in DBCore.materialize_items(ws, ["a", "b", "c", "d"])] == 1:4
            @test READS[] == reads + 2
        finally
            close_workspace!(ws)
        end
    end
end

@testitem "a failing member fails its groups until it is repaired" setup=[GroupTests] begin
    # The failing read is expected: its error log is hidden.
    Base.CoreLogging.with_logger(Base.CoreLogging.NullLogger()) do; mktempdir() do dir
        root, depot = mkpath(joinpath(dir, "files")), mkpath(joinpath(dir, "depot"))
        write_files(root)
        write(joinpath(root, "c.dat"), "c x")
        in_workspace(root, depot) do ws
            @test !isempty(workspace_status(ws).errors)
            @test DBCore.readiness(ws, whole(ws)) == DBCore.FAILED

            write(joinpath(root, "c.dat"), "c 4")
            changed(ws)
            @test share(ws, "files/c.dat") == 0.5
            @test total(ws, whole(ws)) == 8
            @test isempty(workspace_status(ws).errors)
        end
    end; end
end

@testitem "a file that gives one id twice fails, also after reopening, without being read again" setup=[GroupTests] begin
    # The failing read is expected: its error log is hidden.
    Base.CoreLogging.with_logger(Base.CoreLogging.NullLogger()) do; mktempdir() do dir
        root, depot = mkpath(joinpath(dir, "files")), mkpath(joinpath(dir, "depot"))
        write(joinpath(root, "a.dat"), "a 1\na 2")
        in_workspace(ws -> (@test Set(DBCore.items(ws)) == Set([whole(ws), "files/a.dat"]) && !isempty(workspace_status(ws).errors)), root, depot)
        reads = READS[]
        in_workspace(root, depot) do ws
            @test Set(DBCore.items(ws)) == Set([whole(ws), "files/a.dat"]) && !isempty(workspace_status(ws).errors)
            @test READS[] == reads
        end
    end; end
end

@testitem "reopening restores groups and their members without running them, and a code change makes their results stale" setup=[GroupTests] begin
    mktempdir() do dir
        root, depot = mkpath(joinpath(dir, "files")), mkpath(joinpath(dir, "depot"))
        write_files(root)
        in_workspace(_ -> nothing, root, depot)
        reads, processes = READS[], (GROUP_PROCESSES[], MEMBER_PROCESSES[])
        in_workspace(root, depot) do ws
            @test total(ws, whole(ws)) == 8 && share(ws, "files/run/a.dat") == 0.125
            @test (READS[], (GROUP_PROCESSES[], MEMBER_PROCESSES[])) == (reads, processes)

            @eval GroupTests total_scale() = 2
            Base.invokelatest(DBCore.check_code!, ws)
            wait_workspace_idle!(ws; timeout=20)
            @test total(ws, whole(ws)) == 16 && share(ws, "files/run/a.dat") == 0.0625
            @test READS[] == reads
        end
    end
end

@testitem "two calls that give a version of one item at one depth both show the conflict" setup=[GroupTests] begin
    conflict_workspace(false) do ws
        @test length(workspace_status(ws).errors) == 2
        @test API.data(ws["files/run/a.dat"]).value == [1.0]
    end
end

@testitem "a group process that takes the result of a member process of its group fails the project instead of running without end" setup=[GroupTests] begin
    ROUNDS[] = 0
    conflict_workspace(true) do ws
        @test !isempty(workspace_status(ws).errors)
        @test ROUNDS[] <= 4
    end
end
