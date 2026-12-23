include("common.jl")   # Ctrl+C for the process whose pid is the argument, from another process
attach(parse(Int, ARGS[1]))
@ccall K.SetConsoleCtrlHandler(C_NULL::Ptr{Cvoid}, 1::Cint)::Cint
note("ctrl+c sent ", @ccall(K.GenerateConsoleCtrlEvent(0::UInt32, 0::UInt32)::Cint)); sleep(0.5)
