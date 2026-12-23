# Does the C library still print into a pipe after Julia left its console?
log(x...) = open(io -> println(io, x...), ENV["TRIAL_LOG"], "a")
r, w = Base.link_pipe(true, false); keep = Base.PipeEndpoint(w)
std() = [@ccall("kernel32".GetStdHandle((-9 - k)::Int32)::Ptr{Cvoid}) for k in 1:3]
os() = [@ccall(_get_osfhandle(k::Cint)::Ptr{Cvoid}) for k in 0:2]
kind(h) = @ccall "kernel32".GetFileType(h::Ptr{Cvoid})::UInt32
hex(p) = string(UInt(p); base=16)
state(t) = log(rpad(t, 16), " std ", join(hex.(std()), ' '), " fd ", join(hex.(os()), ' '), " kinds ", join(Int.(kind.(std())), ' '), " / ", join(Int.(kind.(os())), ' '), " puts ", ccall(:puts, Cint, (Cstring,), "x"))
log("pipe ", w); state("start")
redirect_stdout(keep); state("after redirect")
@ccall setvbuf((@ccall(__iob_func()::Ptr{Cvoid}) + 48)::Ptr{Cvoid}, C_NULL::Ptr{UInt8}, 4::Cint, 0::Csize_t)::Cint; state("after setvbuf")
s = std(); foreach(k -> (@ccall "kernel32".SetStdHandle((-9 - k)::Int32, C_NULL::Ptr{Cvoid})::Cint), 1:3); state("hidden")
@ccall "kernel32".FreeConsole()::Cint; state("after free")
@ccall "kernel32".AllocConsole()::Cint; state("after alloc")
foreach((k, h) -> (@ccall "kernel32".SetStdHandle((-9 - k)::Int32, h::Ptr{Cvoid})::Cint), 1:3, s); state("restored")
redirect_stdin(devnull); state("after devnull")
