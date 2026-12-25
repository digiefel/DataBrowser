# How a coding agent, such as Claude Code in a terminal of DataBrowserLive, runs Julia code in the process
# of the workspace, where the user sees it. The agent has a shell, so the host offers plain HTTP: the code goes in as
# text, and what a REPL would show comes back as text.
#
#     agent ── curl: the code ──▶ ┌───────────────┐ ── the code and its result ──▶ the window of the REPL `agent`
#     agent ◀── the result ────── │     host      │
#                                 └───────────────┘ ◀── evaluated in `Main`, as every REPL
#
# The address is the one of the WebSocket of `serve`, with `http` in place of `ws`: `http://127.0.0.1:<port>/<token>`. The
# page of a window passes it to each shell that it opens, in the variable `DATABROWSER_URL`. A read of the address itself gives the guide, `docs/agents.md`, with the REPLs
# that run now, so the instructions always belong to the version that runs, and a skill has to say
# only when to read them.
#
# | Request | Answer |
# | --- | --- |
# | `GET /` | the guide |
# | `POST /repl/<REPL id>`, with code as its body | what the code printed and its value, or its error; starts the REPL if needed |
# | `GET /repl/<REPL id>` | the last lines that the window of the REPL shows |
# | `GET /repl/<REPL id>/wait` | the answer of the code that still runs |
# | `POST /repl/<REPL id>/stop` | stops that code, as Ctrl+C does, and gives its answer |
# | `GET /view/<view id>` | the path of a new picture of the view, as the window shows it, and the errors of its renderer |
#
# Any code can run here, so the server refuses a request without the token, and one with the header `Origin`,
# which a browser adds when a web page sends code to an address of another site.
#
# TODO: code runs only in the further REPLs, not in `main`, whose inputs Julia's own loop evaluates.
# TODO: what a C library prints is missing in the answer, as in the window.

const GUIDE_FILE = joinpath(@__DIR__, "..", "docs", "agents.md")
include_dependency(GUIDE_FILE)
const GUIDE = read(GUIDE_FILE, String)

# How long an answer waits for the code, in seconds, unless the request says otherwise. The shell of an agent often
# stops a command after two minutes.
const ANSWER_WAIT = 60

# The most characters of an answer. The text in the middle of a longer one is left out, since an error often
# comes last.
const ANSWER_LENGTH = 12_000

# Answer the HTTP request of an agent, for the server whose token is `token`.
function serve_agent(workspace, repls::REPLs, pictures::Pictures, token::String, request)
    ## The latest world, so that a value shows with the methods defined since the server started.
    status, text = try
        Base.invokelatest(answer_agent, workspace, repls, pictures, token, request)
    catch error
        500, "The request failed: " * sprint(showerror, error)
    end
    @debug "An agent asked" method=request.method target=chopprefix(request.target, "/" * token) code=String(copy(request.body)) status text
    return HTTP.Response(status, ["Content-Type" => "text/plain; charset=utf-8"], endswith(text, '\n') ? text : text * "\n")
end

# The status and the text of the answer to `request`.
function answer_agent(workspace, repls::REPLs, pictures::Pictures, token::String, request)::Tuple{Int,String}
    path, query = (split(request.target, '?'; limit=2)..., "")
    place = split(path, '/'; keepempty=false)
    given = isempty(place) ? "" : popfirst!(place)
    (HTTP.hasheader(request, "Origin") || !allowed("/" * given, "", token)) &&
        return 403, "Refused: use the whole address in \$DATABROWSER_URL, from a program that is no web page."
    options = HTTP.queryparams(String(query))
    seconds = something(tryparse(Float64, get(options, "wait", "")), ANSWER_WAIT)
    method = request.method

    if isempty(place)
        method == "GET" && return 200, guide(workspace)
        return 404, "To run code, send it to a REPL: \$DATABROWSER_URL/repl/agent"
    elseif place[1] == "repl" && length(place) == 2
        id = String(place[2])
        method == "GET" && return window_text(id, something(tryparse(Int, get(options, "lines", "")), 60))
        return run_code(repls, id, String(copy(request.body)), seconds)
    elseif place[1] == "repl" && length(place) == 3 && place[3] in ("wait", "stop")
        repl = @lock REPLS_LOCK get(HOST_REPLS, String(place[2]), nothing)
        (repl === nothing || repl.evaluation[] === nothing) && return 404, "No code of an agent ran in the REPL $(place[2])."
        place[3] == "stop" && !repl.evaluation[].ended && repl.relay.interrupt()
        return 200, answer(repl, repl.evaluation[], place[3] == "stop" ? 5 : seconds)
    elseif place[1] == "view" && length(place) == 2 && method == "GET"
        return view_picture(workspace, pictures, HTTP.unescapeuri(String(place[2])))
    end
    return 404, "Nothing is at /$(join(place, '/')). Read the guide: curl -s \"\$DATABROWSER_URL\""
end

# The guide, with what is true at this moment: the variable of the workspace, and the REPLs that run.
function guide(workspace)::String
    variables = [name for name in names(Main; all=true, imported=true) if isdefined(Main, name) && getglobal(Main, name) === workspace && name !== :ans]
    open = isempty(variables) ? "No variable of `Main` holds the open workspace." : "The variable `$(first(variables))` holds the open workspace."
    running = @lock REPLS_LOCK [(id, occupied(repl)) for (id, repl) in HOST_REPLS]
    lines = ["- `$id`: " * (busy ? "runs code" : "waits for code") for (id, busy) in sort!(running)]
    shared_relay() === nothing || pushfirst!(lines, "- `main`: the REPL of the user, which you can read but not use")
    isempty(lines) && push!(lines, "None yet: `agent` starts when you first send it code.")
    return string(rstrip(GUIDE), "\n\n## Now\n\n", open, " The folder of the project is `", workspace.folder, "`.\n\nThe REPLs that run:\n\n", join(lines, "\n"), "\n")
end

"""
    Evaluation(code)

Code that an agent runs in a REPL. `text` takes what it prints, and then its value or its error. `ended` is true once
all of that is there, and `started` is the time when the code was sent.
"""
mutable struct Evaluation
    const code::String
    const started::Float64
    const text::Vector{UInt8}
    @atomic ended::Bool
end
Evaluation(code::String) = Evaluation(code, time(), UInt8[], false)

# Whether `repl` evaluates, or has code of an agent that did not end.
occupied(repl::HostREPL) = repl.backend.in_eval || (repl.evaluation[] !== nothing && !@atomic(repl.evaluation[].ended))

# Run `code` in the REPL `id`, which starts if it does not run, and give the answer within `seconds`.
function run_code(repls::REPLs, id::String, code::String, seconds)::Tuple{Int,String}
    isempty(strip(code)) && return 400, "The request holds no code. Send it as the body: --data-binary @- <<'END'"
    id == "main" && return 400, "The REPL `main` belongs to the user. Use the REPL `agent`: it has the same variables."
    evaluation = Evaluation(String(rstrip(code)))
    repl = running!(repls, id, 40, 120)
    @lock REPLS_LOCK begin
        ending(repl) && return 409, "Not run: the REPL `$id` was closing. Send the code again."
        if occupied(repl)
            return 409, "Not run: the REPL `$id` still runs other code. " * choices(id) *
                        " Or send the code to another REPL, such as \$DATABROWSER_URL/repl/$(id)2, which has the same variables."
        end
        repl.evaluation[] = evaluation
    end
    run_at_prompt(repl, evaluation)
    return 200, answer(repl, evaluation, seconds)
end

# Give `evaluation` to the task that evaluates the inputs of `repl`, once the REPL shows its prompt. Right after
# the REPL started, or after an input of the user, the prompt takes a moment.
function run_at_prompt(repl::HostREPL, evaluation::Evaluation)
    errormonitor(Threads.@spawn begin
        while !(@atomic(evaluation.ended) || shows_prompt(repl.frontend, repl.relay))
            sleep(0.01)
        end
        @atomic(evaluation.ended) || put!(repl.backend.repl_channel, (evaluation, 0))
    end)
    return
end

# End code that its REPL can't run any more.
cancel(::Nothing) = nothing
function cancel(evaluation::Evaluation)
    @atomic(evaluation.ended) && return
    append!(evaluation.text, codeunits("Not run: the REPL closed. Send the code again to start a new one."))
    @atomic evaluation.ended = true
    return
end

choices(id) = "Wait for its result: curl -s \"\$DATABROWSER_URL/repl/$id/wait\". Stop it: curl -s -X POST \"\$DATABROWSER_URL/repl/$id/stop\"."

# The text of `evaluation`, once it ends or after `seconds`.
function answer(repl::HostREPL, evaluation::Evaluation, seconds)::String
    timedwait(() -> @atomic(evaluation.ended), seconds; pollint=0.01)
    ended = @atomic evaluation.ended
    text = clip(plain(@lock repl.relay.lock String(copy(evaluation.text))))
    ended && return text
    isempty(text) || endswith(text, '\n') || (text *= "\n")
    return text * "[Still running after $(round(Int, time() - evaluation.started)) s. $(choices(repl.relay.id))]"
end

# `text` without colors, and with only the last state of a line that was printed over itself, such as a progress bar.
function plain(text::String)::String
    text = replace(text, r"\e\[[0-9;?]*[ -/]*[@-~]" => "", "\r\n" => "\n")
    return replace(text, r"[^\n]*\r(?=[^\n])" => "")
end

# `text`, without its middle where it is too long.
function clip(text::String)::String
    length(text) <= ANSWER_LENGTH && return text
    half = ANSWER_LENGTH ÷ 2
    return first(text, half) * "\n[… The middle is left out. Print less, or save the value in a variable and look at parts of it.]\n" * last(text, half)
end

# Evaluate `evaluation` as an input of `repl`, in the task that evaluates its inputs. The window shows the
# code and its result above the prompt, which keeps the line that the user is typing. While the code runs, the frontend
# gets no keys and draws nothing, and Ctrl+C stops the code, as with an input of the user.
function evaluate!(repl::HostREPL, evaluation::Evaluation)
    relay, code = repl.relay, evaluation.code
    window = RelayStream(relay)
    ## The user may have entered an input since `run_at_prompt` saw the prompt, and the next prompt is not there yet.
    erase_prompt(repl.frontend, relay) || return run_at_prompt(repl, evaluation)
    printstyled(window, "julia> "; color=:green, bold=true)
    println(window, replace(code, "\n" => "\n       "))
    relay.printed = evaluation.text
    ## Julia evaluates with a backend, which takes the result here instead of the frontend.
    asked = REPL.REPLBackend(Channel{Any}(1), Channel{Any}(1), false, repl.backend.ast_transforms)
    repl.backend.in_eval = true
    try
        REPL.eval_user_input(Base.parse_input_line(with_help(code); filename=relay.id), asked, Main)
        value, failed = take!(asked.response_channel)
        quiet = isempty(evaluation.text)
        ## Where the code left a line open, the result starts on the next one.
        quiet || last(evaluation.text) == UInt8('\n') || println(window)
        if failed
            show_failure(window, value)
        elseif value === nothing
            quiet && keep_printed(relay, codeunits("nothing"))
        elseif !REPL.ends_with_semicolon(code)
            Base.invokelatest(display, value)
        end
    catch
        show_failure(window, current_exceptions())
    end
    relay.printed = nothing
    repl.backend.in_eval = false
    println(window)
    draw_prompt(repl.frontend, relay)
    @atomic evaluation.ended = true
    return
end

# `code` with each line `?name` replaced by code that shows the documentation of the name. A REPL takes such a line only
# alone, and agents also write it among others.
with_help(code) = replace(code, r"^\?\s*\S+\s*$"m => line ->
    "display(Main.eval(Base.REPL_MODULE_REF[].helpmode(stdout, $(repr(strip(chopprefix(line, "?")))), Main)))")

shown(value)::String = sprint(io -> show(io, MIME("text/plain"), value); context=(:limit => true, :displaysize => (40, 120), :module => Main))

# Show the exceptions `value` in the window.
function show_failure(window::IO, value)
    ## The place where an agent stopped its code says nothing about the code.
    first(value).exception isa InterruptException && return println(window, "Stopped.")
    value = Base.scrub_repl_backtrace(value)
    setglobal!(Base.MainInclude, :err, value)
    Base.invokelatest(Base.display_error, IOContext(window, :stacktrace_types_limited => Ref(false)), value)
    return
end

# Whether the window shows the prompt of `repl`. The frontend counts the rows that its prompt takes, and sets them to 0
# when an input is entered.
function shows_prompt(repl::REPL.LineEditREPL, relay::Relay)::Bool
    state = repl.mistate
    (state === nothing || !relay.raw) && return false
    mode = REPL.LineEdit.state(state)
    return mode isa Union{REPL.LineEdit.PromptState,REPL.LineEdit.PrefixSearchState} && mode.ias.num_rows > 0
end

# Take the prompt off the window and keep the keys from the frontend, until `draw_prompt`. Give `false` if there is no
# prompt.
function erase_prompt(repl::REPL.LineEditREPL, relay::Relay)::Bool
    repl.mistate === nothing && return false
    return @lock repl.mistate.line_modify_lock begin
        shows_prompt(repl, relay) || return false
        mode = REPL.LineEdit.state(repl.mistate)
        REPL.LineEdit.clear_input_area(REPL.LineEdit.terminal(mode), mode)
        ## The keys that the frontend has not read yet wait too. It reads them under the lock held here, so
        ## `readavailable` never waits.
        waiting = relay.keys.out
        @lock relay.lock relay.typed = bytesavailable(waiting) > 0 ? readavailable(waiting) : UInt8[]
        set_raw!(relay, false)
        true
    end
end
function draw_prompt(repl::REPL.LineEditREPL, relay::Relay)
    ## The frontend may hold its lock while it waits for a key that `erase_prompt` took back, so the keys go first.
    @lock relay.lock begin
        typed, relay.typed = relay.typed, nothing
        isopen(relay.keys.in) && write(relay.keys.in, typed)
    end
    @lock repl.mistate.line_modify_lock begin
        set_raw!(relay, true)
        REPL.LineEdit.refresh_line(repl.mistate)
    end
    return
end

# Save a picture of the view `id`, and give its path with the errors of the renderer.
function view_picture(workspace, pictures::Pictures, id::String)::Tuple{Int,String}
    known = collect(String, keys(views(workspace)))
    id in known || return 404, "No view `$id`. " * (isempty(known) ? "The workspace has none." : "The views: " * join(known, ", ") * ".")
    found = picture(pictures, id)
    found === nothing && return 404, "No window shows the view `$id`. Ask the user to open it."
    found === missing && return 504, "The window did not answer in time. Ask again."
    errors = found["errors"]
    said = isempty(errors) ? "The window reports no errors." : "The window reports errors:\n\n" * join(errors, "\n\n")
    bytes = get(found, "bytes", nothing)
    bytes === nothing && return 200, "No picture: $(found["problem"]).\n" * said
    path = joinpath(pictures.folder, replace(id, r"[^\w-]" => "_") * ".png")
    write(path, bytes)
    return 200, "Picture: $path\n" * said
end

# The status and the last `lines` lines that the window of the REPL `id` shows.
function window_text(id::String, lines::Int)::Tuple{Int,String}
    running = @lock REPLS_LOCK sort!(collect(keys(HOST_REPLS)))
    shared_relay() === nothing || pushfirst!(running, "main")
    id in running || return 404, "No REPL `$id` runs. " * (isempty(running) ? "None runs yet." : "These run: " * join(running, ", ") * ".")
    text = ask(DESKTOP_APP[], Dict{String,Any}("op" => "read", "address" => "terminal/$id/text"))["text"]
    return 200, join(last(split(rstrip(text), '\n'), lines), '\n')
end
