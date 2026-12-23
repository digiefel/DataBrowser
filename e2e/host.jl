atexit(() -> haskey(ENV, "TRIAL_LOG") && open(io -> println(io, "exit last"), ENV["TRIAL_LOG"], "a"))
include(joinpath(@__DIR__, "light.jl"))
DataBrowser.desktop_command() = haskey(ENV, "TERMINAL_PROGRAM") ? `$(ENV["TERMINAL_PROGRAM"]) --idle-seconds 5` : `$(Base.julia_cmd()) --startup-file=no --threads=2 --project=$(joinpath(ENV["TRIAL_ROOT"], "lib", "DataBrowserLive", "TerminalServer")) -m TerminalServer --idle-seconds 5`
DataBrowser.desktop_depot() = join(DEPOT_PATH, Sys.iswindows() ? ';' : ':')
app = DataBrowser.DESKTOP_APP[] = DataBrowser.start_desktop_app()
DataBrowser.share_repl!(app)
repls = DataBrowser.REPLs(mktempdir())
write(ENV["TRIAL_ADDRESS"], app.address)
