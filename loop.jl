# Whether Ctrl+C from another process stops a computation that never waits, on the main thread
include("common.jl"); Base.exit_on_sigint(false)
note("DO loop ", getpid())
try; while true; rand(10); end; catch e; note("main thread loop stopped by ", typeof(e)); end
note("HOST DONE"); sleep(1)
