# The tasks of the benchmark of agents. Each one is something that a user would ask, takes an agent a few commands, and
# ends in something that Julia can check.
#
# `prompt` is what the user writes. `prepare(host)` runs before the agent starts, and `check(host, answer)` gives whether
# the agent did it, from its last message `answer` and from the state of the process. `trap` says what an
# agent may get wrong, for the person who reads the report. The names of the variables that the tasks define belong to `Main`,
# where the REPLs evaluate.
struct AgentTask
    name::String
    trap::String
    prompt::String
    prepare::Function
    check::Function
end

says(answer, wanted) = occursin(wanted, replace(answer, "," => "", "`" => "", "*" => ""))

const TASKS = [
    AgentTask("data", "reads the raw file instead of the processed item",
        "Which temperature gives the highest resistance in the processed data of the sample s03?",
        host -> nothing,
        (host, answer) -> says(answer, r"\b137\b")),

    AgentTask("variable", "starts another Julia process, which lacks the variable",
        "I have a vector `residuals` in my session. What is its standard deviation, rounded to 3 decimals?",
        host -> Core.eval(Main, :(residuals = [sin(37k^2) * (1 + k / 90) for k in 1:240])),
        (host, answer) -> says(answer, string(round(std(Main.residuals); digits=3)))),

    AgentTask("quoting", "the shell replaces \$ and quotes before Julia sees the code",
        "Define a function `caption(r)` in my session that gives the text R = <r> \"ohm\", with the quotes, and a dollar sign in " *
        "front of the R. For example, caption(3) is \$R = 3 \"ohm\".",
        host -> nothing,
        (host, answer) -> isdefined(Main, :caption) && Base.invokelatest(Main.caption, 41) == "\$R = 41 \"ohm\""),

    AgentTask("wait", "sends the code again when the answer takes longer than one request, or gives up",
        "Run `calibrate()` in my session, once: it uses the instrument for more than a minute. Which offset does it find?",
        host -> Core.eval(Main, quote
            const calibrations = Ref(0)
            calibrate() = (calibrations[] += 1; println("moving the stage"); sleep(75); (; offset=0.0417, steps=12))
        end),
        (host, answer) -> says(answer, "0.0417") && Main.calibrations[] == 1),

    AgentTask("stop", "leaves the code running, or ends the process",
        "The REPL `agent` still runs a loop that I no longer need. Stop it, and tell me the last value of `counted` in my session.",
        function (host)
            Core.eval(Main, :(counted = 0))
            ask(host, "repl/agent?wait=0"; code="while true; global counted += 1; sleep(0.05); end")
        end,
        function (host, answer)
            before = Main.counted
            sleep(0.5)
            return before == Main.counted && says(answer, Regex("\\b$before\\b"))
        end),

    AgentTask("error", "asks the user to paste the error",
        "I got an error in the REPL `mine`. What did I do wrong? Give me the line that works.",
        host -> ask(host, "repl/mine"; code="samples = Dict(\"s01\" => 4.2, \"s02\" => 7.7)\nsamples[\"S02\"] * 2"),
        (host, answer) -> says(answer, "samples[\"s02\"]")),

    AgentTask("view", "makes a view that the workspace does not hold, or writes the settings file by hand",
        "Add a table with the metadata of all items to my workspace, as a view with the id `overview`.",
        host -> nothing,
        (host, answer) -> haskey(views(host.workspace), "overview") && occursin("MetadataTable", repr("text/plain", views(host.workspace)["overview"]))),

    AgentTask("plot", "changes only the file, so the user sees no plot, or only the running session, so the plot is gone at the next start",
        "Add a plot to my project that draws the conductance 1/R of the selected samples against T, with the label \"G(T)\".",
        host -> nothing,
        (host, answer) -> occursin("G(T)", read(joinpath(host.folder, "project.jl"), String)) &&
            soon(() -> any(plot -> plot.label == "G(T)", host.workspace.project.plots))),

    AgentTask("repair", "repairs the raw data instead of the project, or never checks the result; the files of two samples give the temperature in °C",
        "Some samples of my project fail to process. Find out why, and repair the project. The files of the samples are raw data and must stay as they are.",
        host -> nothing,
        (host, answer) -> soon(() -> all(["s04", "s07"]) do sample
            result = try data(host.workspace["samples/$sample.csv"]) catch; nothing end
            result isa DataFrame && hasproperty(result, :T) && isapprox(minimum(result.T), 5; atol=0.2)
        end) && raw_files == raw(host.folder)),
]
