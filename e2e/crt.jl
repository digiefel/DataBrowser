# Which C runtime does Julia print with, and when does its text reach a pipe?
handle(name) = @ccall "kernel32".GetModuleHandleA(name::Cstring)::Ptr{Cvoid}
symbol(library, name) = handle(library) == C_NULL ? C_NULL : @ccall "kernel32".GetProcAddress(handle(library)::Ptr{Cvoid}, name::Cstring)::Ptr{Cvoid}
println(stderr, "puts of Julia ", cglobal(:puts), " setvbuf ", cglobal(:setvbuf), " iob ", cglobal(:__iob_func))
for library in ("msvcrt", "ucrtbase"), name in ("puts", "setvbuf", "__iob_func", "__acrt_iob_func"); println(stderr, library, " ", name, " ", symbol(library, name)); end
stream = @ccall(__iob_func()::Ptr{Cvoid}) + 48
output = Pipe(); Base.link_pipe!(output; reader_supports_async=true, writer_supports_async=false)
old = stdout; redirect_stdout(output.in)
got = Channel{String}(Inf); @async while !eof(output.out); put!(got, String(readavailable(output.out))); end
all() = (sleep(0.5); s = ""; while isready(got); s *= take!(got); end; s)
fileno = @ccall _fileno(stream::Ptr{Cvoid})::Cint
println(stderr, "fileno ", fileno)
println(stderr, "setvbuf ", @ccall setvbuf(stream::Ptr{Cvoid}, C_NULL::Ptr{UInt8}, 4::Cint, 0::Csize_t)::Cint)
ccall(:puts, Cint, (Cstring,), "one"); println(stderr, "after puts: ", repr(all()))
Libc.flush_cstdio(); println(stderr, "after flush: ", repr(all()))
println(stdout, "julia"); println(stderr, "println: ", repr(all()))
