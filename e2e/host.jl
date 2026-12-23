atexit(() -> haskey(ENV, "TRIAL_LOG") && open(io -> println(io, "exit last"), ENV["TRIAL_LOG"], "a"))
include(joinpath(@__DIR__, "light.jl"))
DataBrowser.desktop_command() = haskey(ENV, "TERMINAL_PROGRAM") ? `$(ENV["TERMINAL_PROGRAM"]) --idle-seconds 5` : `$(Base.julia_cmd()) --startup-file=no --threads=2 --project=$(joinpath(ENV["TRIAL_ROOT"], "lib", "DataBrowserLive", "TerminalServer")) -m TerminalServer --idle-seconds 5`
DataBrowser.desktop_depot() = join(DEPOT_PATH, Sys.iswindows() ? ';' : ':')
if Sys.iswindows()
log(x...) = open(io -> println(io, x...), ENV["TRIAL_LOG"], "a")
std() = [@ccall("kernel32".GetStdHandle((-9 - k)::Int32)::Ptr{Cvoid}) for k in 1:3]
os() = [@ccall(_get_osfhandle(k::Cint)::Ptr{Cvoid}) for k in 0:2]
kind(h) = @ccall "kernel32".GetFileType(h::Ptr{Cvoid})::UInt32
hex(p) = string(UInt(p); base=16)
state(t) = log(rpad(t, 16), " std ", join(hex.(std()), ' '), " fd ", join(hex.(os()), ' '), " kinds ", join(Int.(kind.(std())), ' '), " / ", join(Int.(kind.(os())), ' '), " puts ", ccall(:puts, Cint, (Cstring,), "x"))
log("pipe ", w); state("start")
state("start")
end
app = DataBrowser.DESKTOP_APP[] = DataBrowser.start_desktop_app()
DataBrowser.share_repl!(app)
repls = DataBrowser.REPLs(mktempdir())
write(ENV["TRIAL_ADDRESS"], app.address)
Sys.iswindows() && state("shared")
