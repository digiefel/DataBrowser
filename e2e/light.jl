# Stands for the package DataBrowser in a trial: its REPL code and its connection to the desktop app.
module DataBrowser
const ROOT = ENV["TRIAL_ROOT"]
module DataBrowserCore; function request end; end
import MsgPack, HTTP
using RuntimeTransport: receive!, Parts, new_token
include_string(@__MODULE__, replace(read(joinpath(ROOT, "src", "REPLs.jl"), String), "import DataBrowserCore: request" => "import .DataBrowserCore: request"), "REPLs.jl")
browser = read(joinpath(ROOT, "src", "Browser.jl"), String)
piece = browser[first(findfirst("# The command of the desktop app DataBrowserLive, which", browser)):first(findfirst("\"\"\"\n    Browser\n", browser))-1]
include_string(@__MODULE__, piece, "Browser.jl")
include(joinpath(ROOT, "src", "SharedREPL.jl"))
end
