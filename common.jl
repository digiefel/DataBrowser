const K = "kernel32"
note(x...) = open(io -> println(io, x...), ENV["TRIAL_LOG"], "a")
err() = Int(Libc.GetLastError())
attach(pid) = (free = @ccall(K.FreeConsole()::Cint); ok = @ccall(K.AttachConsole(pid::UInt32)::Cint); note("attach $pid: free=$free ok=$ok err=$(ok==0 ? err() : 0)"); ok != 0)
opencon(name) = @ccall K.CreateFileW(push!(transcode(UInt16, name), 0)::Ptr{UInt16}, 0xC0000000::UInt32, 3::UInt32, C_NULL::Ptr{Cvoid}, 3::UInt32, 0::UInt32, C_NULL::Ptr{Cvoid})::Ptr{Cvoid}
function put(h, s)
    n = Ref{UInt32}(0); b = Vector{UInt8}(s)
    ok = @ccall gc_safe=true K.WriteFile(h::Ptr{Cvoid}, b::Ptr{UInt8}, length(b)::UInt32, n::Ref{UInt32}, C_NULL::Ptr{Cvoid})::Cint
    (ok, ok == 0 ? err() : 0)
end
mode(h) = (m = Ref{UInt32}(0); ok = @ccall(K.GetConsoleMode(h::Ptr{Cvoid}, m::Ref{UInt32})::Cint); (ok, m[], ok == 0 ? err() : 0))
setmode(h, m) = (ok = @ccall(K.SetConsoleMode(h::Ptr{Cvoid}, m::UInt32)::Cint); (ok, ok == 0 ? err() : 0))
function csize(h)
    b = zeros(UInt8, 22); ok = @ccall K.GetConsoleScreenBufferInfo(h::Ptr{Cvoid}, b::Ptr{UInt8})::Cint
    (ok, Tuple(Int.(reinterpret(Int16, b)[1:2])), ok == 0 ? err() : 0)
end
function get(h)
    n = Ref{UInt32}(0); b = zeros(UInt8, 100)
    ok = @ccall gc_safe=true K.ReadFile(h::Ptr{Cvoid}, b::Ptr{UInt8}, 100::UInt32, n::Ref{UInt32}, C_NULL::Ptr{Cvoid})::Cint
    (ok, String(b[1:n[]]), ok == 0 ? err() : 0)
end
