
@testitem "an answer travels in parts that take turns" begin
    answers = Channel{Pair{UInt32,Vector{UInt8}}}(Inf)
    big = rand(UInt8, 2PART + 10)
    put!(answers, UInt32(7) => big)
    put!(answers, UInt32(8) => UInt8[1, 2, 3])
    close(answers)
    sent = Vector{UInt8}[]
    send_in_parts(part -> push!(sent, part), answers)
    ## The small answer goes between the first and the second part of the big one.
    @test [part[1] for part in sent] == [7, 8, 7, 7]
    @test [part[5] for part in sent] == [0, 1, 0, 1]
    parts = Parts()
    received = filter(!isnothing, [receive!(parts, part) for part in sent])
    @test received == [UInt32(8) => UInt8[1, 2, 3], UInt32(7) => big]
    @test isempty(parts.pending)
end

@testitem "a client needs the token and a trusted origin" begin
    token = new_token()
    @test occursin(r"^[0-9a-f]{32}$", token)
    @test new_token() != token
    @test allowed("/" * token, "", token)
    @test allowed("/" * token, "nativewebviews://localhost", token)
    @test allowed("/" * token, "http://localhost:5173", token)
    @test !allowed("/", "", token)
    @test !allowed("/" * "0"^32, "", token)
    @test !allowed("/" * token * "x", "", token)
    @test !allowed("/" * token, "https://example.com", token)
    ## The web client that this server gave, through the address of a private network.
    @test allowed("/" * token, "https://desk.example.ts.net", token, "desk.example.ts.net")
    @test !allowed("/" * token, "https://example.com", token, "desk.example.ts.net")
end
