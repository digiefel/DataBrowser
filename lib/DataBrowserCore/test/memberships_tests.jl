@testsetup module MembershipTests

using Test, DataBrowserCore, DataBrowserSources
using DataBrowserCache: DuckDBStore
import DataBrowserAPI as API
import DataBrowserCore.Workspace as W
import Tables
import DataBrowserAPI
include("scanned_folder.jl")

# Memberships stated from both sides: a point names its groups with `groups`, a bag lists its
# members with `members`, and a mark is a group that states none of its own. Each line of a file
# gives one value: `point a 1 G H`, `bag G 1 a b` or `mark T`.
struct MembershipProject <: API.AbstractProject
    values::String
    source::ScannedFolder
end
MembershipProject(values::String, root::String) = MembershipProject(values, ScannedFolder(root))
API.sources(project::MembershipProject) = [project.source]
API.eager(::MembershipProject, ::API.AbstractDataItem) = true
API.project_name(::MembershipProject) = "memberships"
API.storage(project::MembershipProject, ::Type{<:API.AbstractDataItem}, _) = DuckDBStore(project.values)

struct Point <: API.AbstractDataItem
    name::String
    value::Float64
    groups::Vector{String}
end
API.id(point::Point) = point.name
API.data(point::Point) = point.value
API.groups(point::Point) = point.groups

struct Bag <: API.AbstractGroup
    name::String
    value::Float64
    members::Vector{String}
end
API.id(bag::Bag) = bag.name
API.data(bag::Bag) = bag.value
API.members(bag::Bag) = bag.members

# The ids of the points of a bag, as its group process takes them, under the id `B:names`.
struct Names <: API.AbstractDataItem
    name::String
    names::String
end
API.id(names::Names) = names.name
API.data(names::Names) = names.names

struct Mark <: API.AbstractGroup
    name::String
end
API.id(mark::Mark) = mark.name
API.data(::Mark) = nothing

# The later version of a point that the member process of its bag gives: it names no group.
struct Placed <: API.AbstractDataItem
    name::String
    value::Float64
end
API.id(placed::Placed) = placed.name
API.data(placed::Placed) = placed.value

const CALLS = Threads.Atomic{Int}(0)
function API.read(::MembershipProject, ::ScannedFolder, file::SourceFile)
    Threads.atomic_add!(CALLS, 1)
    values = API.AbstractDataItem[]
    for (kind, name, rest...) in split.(eachline(file.filepath))
        kind == "point" && push!(values, Point(name, parse(Float64, rest[1]), String.(rest[2:end])))
        kind == "bag" && push!(values, Bag(name, parse(Float64, rest[1]), String.(rest[2:end])))
        kind == "mark" && push!(values, Mark(name))
    end
    return values
end
# The process of a bag gives a new item, so that the bag stays the version that the reads give.
function API.process(::MembershipProject, bag::Bag, points::AbstractVector{Point})
    Threads.atomic_add!(CALLS, 1)
    return Names(bag.name * ":names", join(API.id.(points), ","))
end
# A mark counts its points.
function API.process(::MembershipProject, mark::Mark, points::AbstractVector{Point})
    Threads.atomic_add!(CALLS, 1)
    return Placed(mark.name, length(points))
end
# A bag of value 0 leaves its points as they are.
function API.process(::MembershipProject, point::Point, bag::Bag)
    Threads.atomic_add!(CALLS, 1)
    return bag.value == 0 ? point : Placed(point.name, point.value + bag.value)
end

# `f(workspace, write)` for a workspace of the files in a new folder, where `write(name, text)`
# writes a file, and `write(name, nothing)` deletes it; with a `depot`, it keeps its catalog there.
function memberships(f; depot=mktempdir(), root=mkpath(joinpath(depot, "files")))
    write_file(name, text) = (path = joinpath(root, name); text === nothing ? rm(path) : write(path, text))
    Base.set_active_project(joinpath(depot, "Project.toml"))
    ws = open_workspace(MembershipProject(joinpath(depot, "values.duckdb"), root))
    try
        wait_workspace_idle!(ws; timeout=20)
        f(ws, write_file)
    finally
        close_workspace!(ws)
        Base.set_active_project(ENVIRONMENT)
    end
end

# The ids of the members of `group`, sorted.
held(ws, group) = sort(W.query(ws, "SELECT member_id FROM members WHERE group_id = '$group'").member_id)
value(ws, x) = haskey(ws, x) ? API.data(ws[x]) : nothing
listed(ws, x) = value(ws, x * ":names")
# Report the files as they are now, and wait until the workspace has done the work.
settle(ws) = (scan!(only(ws.sources).source); wait_workspace_idle!(ws; timeout=20))

# A workspace keeps its catalog and its settings in the folder of the active environment. A test
# that needs them of its own makes a temporary folder the active environment, then this one again.
const ENVIRONMENT = Base.active_project()

export ENVIRONMENT, API, CALLS, held, listed, memberships, settle, value

end

@testitem "groups that reads state from both sides gather their members, and keep them while one read gives them" setup=[MembershipTests] begin
    memberships() do ws, write_file
        # A group that no call gives gathers the points of two files that name it.
        write_file("x.dat", "point a 1 G\npoint c 3 G")
        write_file("y.dat", "point b 2 G")
        settle(ws)
        @test held(ws, "G") == ["a", "b", "c"]
        @test !haskey(ws, "G")

        # Two files give the bag B, equal but for its members: one bag, with the members of both,
        # which its process takes in the order of their ids.
        write_file("x.dat", "point a 1 G\npoint c 3 G\nbag B 0 c a")
        write_file("y.dat", "point b 2 G\nbag B 0 b")
        settle(ws)
        @test held(ws, "B") == ["a", "b", "c"] && listed(ws, "B") == "a,b,c"

        # A point that the bag lists and that names the bag stays when one side no longer states it.
        write_file("y.dat", "point b 2 G B\nbag B 0")
        settle(ws)
        @test held(ws, "B") == ["a", "b", "c"]
        write_file("y.dat", "point b 2 B\nbag B 0")
        settle(ws)
        @test held(ws, "G") == ["a", "c"] && held(ws, "B") == ["a", "b", "c"]

        # The bag stays while one file gives it, with the members that this file states.
        write_file("x.dat", nothing)
        settle(ws)
        @test held(ws, "B") == ["b"] && listed(ws, "B") == "b" && held(ws, "G") == []
        write_file("y.dat", "point b 2")
        settle(ws)
        @test !haskey(ws, "B") && held(ws, "B") == []
    end
end

@testitem "values with one id that are not equal conflict until one of them changes" setup=[MembershipTests] begin
    memberships() do ws, write_file
        write_file("x.dat", "point a 1\nbag B 1 a")
        write_file("y.dat", "point b 2\nbag B 2 b")
        settle(ws)
        @test !isempty(workspace_status(ws).errors) && !haskey(ws, "B")
        write_file("y.dat", "point b 2\nbag B 1 b")
        settle(ws)
        @test isempty(workspace_status(ws).errors) && held(ws, "B") == ["a", "b"]
        # Points too: equal ones are one point, and different ones conflict.
        write_file("x.dat", "point a 1\npoint p 5\npoint q 1")
        write_file("y.dat", "point b 2\npoint p 5\npoint q 2")
        settle(ws)
        @test value(ws, "p") == 5 && !haskey(ws, "q") && !isempty(workspace_status(ws).errors)
    end
end

@testitem "a mark without members gathers the points that name it, and a member process keeps its point in the bag" setup=[MembershipTests] begin
    memberships() do ws, write_file
        write_file("x.dat", "mark T\npoint a 1 B\nbag B 10")
        write_file("y.dat", "point b 2 T\npoint c 3 T")
        settle(ws)
        @test held(ws, "T") == ["b", "c"] && value(ws, "T") == 2
        # The member process gives `a` a later version that names no group: `a` stays in `B`.
        settle(ws)
        @test value(ws, "a") == 11 && held(ws, "B") == ["a"]
        # A point that names another group moves.
        write_file("y.dat", "point b 2 B\npoint c 3 T")
        settle(ws)
        @test held(ws, "T") == ["c"] && value(ws, "T") == 1 && held(ws, "B") == ["a", "b"] && value(ws, "b") == 12
    end
end

@testitem "the process of a group receives the members of the group" setup=[MembershipTests] begin
    memberships() do workspace, write_file
        write_file("x.dat", "point x.dat 1 C\nbag C 0")
        write_file("y.dat", "point y 2 C\nbag B 0 x.dat")
        settle(workspace)
        members_of = Dict("B" => ["x.dat"], "C" => ["x.dat", "y"])
        for (group, members) in members_of
            received_by_process = split(API.data(workspace["$group:names"]), ",")
            @test received_by_process == members
        end
    end
end

@testitem "reopening gives the same groups without calls" setup=[MembershipTests] begin
    depot = mktempdir()
    memberships(; depot) do ws, write_file
        write_file("x.dat", "point a 1 G\nbag B 0 a")
        write_file("y.dat", "point b 2 G\nbag B 0 b")
        settle(ws)
        @test held(ws, "B") == ["a", "b"] && held(ws, "G") == ["a", "b"]
    end
    calls = CALLS[]
    memberships(; depot) do ws, _
        @test held(ws, "B") == ["a", "b"] && held(ws, "G") == ["a", "b"] && listed(ws, "B") == "a,b"
        @test CALLS[] == calls
    end
end

@testitem "groups that an earlier session read keep their place when a new file gives them too" setup=[MembershipTests] begin
    mktempdir() do depot
        root = mkpath(joinpath(depot, "files"))
        write(joinpath(root, "a.dat"), "")
        write(joinpath(root, "b.dat"), "")
        # The test needs two Julia processes, one after the other, so the project is code that each
        # process loads from a file. Every file gives an item in the group `P/1`, which is in the
        # group `P`. The two groups hash differently in each process, as a type does after Julia
        # compiles its package again.
        script = joinpath(depot, "project.jl")
        write(script, """
            module EarlierSession
            using DataBrowserCore, DataBrowserSources
            import DataBrowserAPI as API
            struct SessionProject <: API.AbstractProject
                root::String
            end
            API.sources(project::SessionProject) = [DirectorySource(project.root)]
            API.project_name(::SessionProject) = "earlier session"
            struct Part <: API.AbstractGroup
                name::String
            end
            API.id(part::Part) = part.name
            API.data(::Part) = nothing
            API.groups(part::Part) = part.name == "P" ? () : ("P",)
            Base.hash(part::Part, h::UInt) = hash(part.name, hash(getpid(), h))
            struct Entry <: API.AbstractDataItem
                name::String
            end
            API.id(entry::Entry) = entry.name
            API.data(::Entry) = nothing
            API.groups(::Entry) = ("P/1",)
            API.read(::SessionProject, ::DirectorySource, file::SourceFile) = API.AbstractDataItem[Entry(file.filename), Part("P"), Part("P/1")]
            # Open the workspace of the files in `root`, with its catalog in `depot`, and return the
            # members of `P` and of `P/1`.
            function members(depot, root)
                Base.set_active_project(joinpath(depot, "Project.toml"))
                workspace = open_workspace(SessionProject(root))
                try
                    wait_workspace_idle!(workspace; timeout=120)
                    found(group) = query(workspace, "SELECT member_id FROM members WHERE group_id = '\$group'")
                    return [sort(String.(found(group).member_id)) for group in ("P", "P/1")]
                finally
                    close_workspace!(workspace)
                end
            end
            end
            """)
        session = "include(ARGS[1])\nprint(repr(EarlierSession.members(ARGS[2], ARGS[3])))"
        held_in_session() = readchomp(`$(Base.julia_cmd()) --startup-file=no --project=$(Base.active_project()) -e $session $script $depot $root`)
        held_in_session()
        write(joinpath(root, "c.dat"), "")
        @test held_in_session() == repr([["P/1"], ["a.dat", "b.dat", "c.dat"]])
    end
end
