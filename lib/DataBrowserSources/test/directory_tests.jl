@testsetup module DirectoryTests

using DataBrowserAPI: open_source, members, id, fingerprint, watch_source, SourceError
using Test, DataBrowserSources, DataBrowserAPI
using CancellationTokens: CancellationTokenSource, cancel, get_token

# Watch `source` in a task, and give a function that returns the source items of the next complete
# listing: the batches up to the next one with `complete=true`. A walk that a removal interrupts
# reports a `SourceError`, and the next change walks again.
function watched(source)
    batches, stop = Channel{Any}(Inf), CancellationTokenSource()
    task = Threads.@spawn watch_source(source, batch -> put!(batches, batch); cancel_token=get_token(stop))
    function listing()
        found = AbstractDataSourceItem[]
        while true
            batch = take!(batches)
            batch isa SourceError && (empty!(found); continue)
            append!(found, batch.upserts)
            batch.complete && return found
        end
    end
    return listing, () -> (cancel(stop); wait(task))
end

export fingerprint, id, members, open_source, watched

end

@testitem "directory discovery, members and fingerprints" setup=[DirectoryTests] begin
    mktempdir() do dir
        mkpath(joinpath(dir, "nested"))
        mkpath(joinpath(dir, "empty"))
        write(joinpath(dir, "a.dat"), "1")
        write(joinpath(dir, "nested", "b.dat"), "2")
        write(joinpath(dir, ".hidden"), "hidden")
        mkpath(joinpath(dir, ".git"))
        write(joinpath(dir, ".git", "HEAD"), "hidden")
        source = open_source(DirectorySource(dir; name="data"))
        @test id(DirectorySource(dir * "/")) == basename(dir)
        listing, stop = watched(source)
        try
            found = listing()
            # A folder comes before its members.
            @test id.(found) == ["data/a.dat", "data/nested", "data/nested/b.dat"]
            with_id(name) = only(filter(item -> id(item) == name, found))
            @test id.(members(source, with_id("data/nested"))) == ["data/nested/b.dat"]
            @test isempty(members(source, with_id("data/a.dat")))
            original = with_id("data/a.dat")
            write(joinpath(dir, "a.dat"), "changed value")
            changed = only(filter(f -> id(f) == "data/a.dat", listing()))
            @test fingerprint(changed) != fingerprint(original)
        finally
            stop()
        end
        listing, stop = watched(DirectorySource(dir; name="data", recursive=false))
        try
            @test id.(listing()) == ["data/a.dat"]
        finally
            stop()
        end
    end
end

@testitem "directory changes" setup=[DirectoryTests] begin
    mktempdir() do dir
        mkpath(joinpath(dir, "nested"))
        write(joinpath(dir, "a.dat"), "1")
        write(joinpath(dir, "nested", "b.dat"), "2")
        listing, stop = watched(open_source(DirectorySource(dir; name="data")))
        try
            @test Set(id.(listing())) == Set(["data/a.dat", "data/nested", "data/nested/b.dat"])
            write(joinpath(dir, "nested", "c.dat"), "3")
            @test timedwait(() -> "data/nested/c.dat" in id.(listing()), 10) === :ok
            rm(joinpath(dir, "nested"); recursive=true, force=true)
            @test timedwait(() -> id.(listing()) == ["data/a.dat"], 10) === :ok
        finally
            stop()
        end
    end
end
