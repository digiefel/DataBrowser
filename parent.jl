# Stands for the shell in which the user started Julia: it survives Ctrl+C
on_ctrl(::UInt32)::Cint = 1
@ccall "kernel32".SetConsoleCtrlHandler(@cfunction(on_ctrl, Cint, (UInt32,))::Ptr{Cvoid}, 1::Cint)::Cint
run(ignorestatus(`$(Base.julia_cmd()) --startup-file=no -t4,1 $(ARGS[1])`))
