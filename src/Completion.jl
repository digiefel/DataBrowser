# Tab in the REPL completes the address in `workspace["…"]`, one word at a time, as it completes the path of a file:
#
# ```text
#     workspace["                ─ Tab ─▶  views  items  files  tags  …
#     workspace["vi              ─ Tab ─▶  workspace["views
#     workspace["views           ─ Tab ─▶  views/plot  views/tree
#     workspace["views/tree/sta  ─ Tab ─▶  workspace["views/tree/state
# ```
#
# Julia itself completes the ids in `workspace.views["…"]`, since `workspace.views` is a dictionary.

using REPL: LineEdit

# What completes the text after the prompt of Julia: the addresses of a workspace, and for all other text, what the prompt had before.
struct AddressCompletion{P} <: LineEdit.CompletionProvider
    julia::P
end
LineEdit.setmodifiers!(x::AddressCompletion, modifiers::LineEdit.Modifiers) = LineEdit.setmodifiers!(x.julia, modifiers)

function LineEdit.complete_line(x::AddressCompletion, s, mod::Module; hint::Bool=false)
    buffer = LineEdit.buffer(s)
    at = position(buffer)
    typed = match(r"([\w.]+)\[\"([^\"]*)$", String(buffer.data[1:at]))
    ## Julia asks for a hint after each key, so only Tab looks into the workspace.
    (typed === nothing || hint) && return LineEdit.complete_line(x.julia, s, mod; hint)
    names = split(typed[1], '.')
    object = foldl((value, name) -> isdefined(value, Symbol(name)) ? getproperty(value, Symbol(name)) : nothing, names; init=mod)
    object isa DataBrowserCore.Workspace || return LineEdit.complete_line(x.julia, s, mod; hint)
    found = addresses(object, typed[2])
    length(found) > LISTED && empty!(found)
    return LineEdit.NamedCompletion.(found), at - ncodeunits(typed[2]) => at, !isempty(found)
end

# Tab lists at most this many addresses, since the terminal prints them all.
const LISTED = 1000

# The addresses that start with `typed` and have no more words than it, or that continue `typed` by one word if it is an address already.
function addresses(workspace::DataBrowserCore.Workspace, typed::AbstractString)::Vector{String}
    try
        cut = something(findlast('/', typed), 0)
        found = [typed[1:cut] * word for word in DataBrowserCore.next_words(workspace, typed[1:cut]) if startswith(word, typed[cut+1:end])]
        return found == [typed] ? ["$typed/$word" for word in DataBrowserCore.next_words(workspace, typed)] : sort!(found)
    catch
        ## No value is at `typed`.
        return String[]
    end
end

# Complete the addresses at the prompt of `repl`. A REPL that Julia still prepares has no prompt yet.
function complete_addresses!(repl::REPL.LineEditREPL)
    isdefined(repl, :interface) || (repl.interface = REPL.setup_interface(repl))
    prompt = first(repl.interface.modes)
    prompt.complete isa AddressCompletion || (prompt.complete = AddressCompletion(prompt.complete))
    return nothing
end
complete_addresses!(_) = nothing
