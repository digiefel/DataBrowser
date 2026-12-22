@testitem "a client reads each table as an Arrow stream" begin
    using DataBrowser: Arrow, DataBrowserCore, batch

    table(columns...) = DataBrowserCore.Workspace.TablePart(Symbol[first(x) for x in columns], AbstractVector[last(x) for x in columns])
    stream = IOBuffer()
    written(columns...) = (batch(table(columns...), stream); Arrow.Table(take!(seekstart(copy(stream)))))
    ## The columns that the stream marks as JSON.
    json(read) = [name for (name, keys) in Arrow.DataAPI.colmetadatakeys(read) if "json" in keys]

    read = written(:n => [1, 2], :v => [1.5, missing], :label => ["a", "b"], :kind => [:x, :y], :list => [[1.0, 2.0], [3.0]])
    @test read.n == [1, 2] && isequal(read.v, [1.5, missing])
    @test isempty(json(read))
    @test read.label == ["a", "b"] && read.kind == ["x", "y"]
    @test collect.(read.list) == [[1.0, 2.0], [3.0]]
    ## Cells of several types, and values that Arrow has no type for, are JSON text, and the client
    ## knows it from the metadata of the column.
    read = written(:mixed => Any[1, "a", missing], :settings => [Dict("gain" => n) for n in 1:3], :plain => [1, 2, 3])
    @test isequal(read.mixed, ["1", "\"a\"", missing]) && read.settings[1] == "{\"gain\":1}"
    @test sort(json(read)) == [:mixed, :settings]
    ## The buffer keeps nothing of the longer table before it.
    @test propertynames(written(:n => [1])) == [:n]
    ## Text that is not valid UTF-8, such as that of a file in Latin-1, is an error, in every kind of column.
    for cells in (["caf\xe9"], [["caf\xe9"]], Any["caf\xe9", 1], [Dict("name" => "caf\xe9")])
        @test_throws ArgumentError written(:text => cells)
    end
    @test isempty(written(:none => String[]).none)
end
