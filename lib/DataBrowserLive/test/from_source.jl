# The command that runs the desktop app from its source, for the tests and the benchmark of agents, which then need no
# build of it.
const APP_FROM_SOURCE = `$(Base.julia_cmd()) --startup-file=no --threads=2 --project=$(dirname(@__DIR__)) -m DataBrowserLive`
