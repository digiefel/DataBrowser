# The marks that let a terminal change its width without leaving pieces of the prompt behind.
#
# When a terminal gets narrower, its emulator wraps the lines that no longer fit. The shell then draws its prompt
# again, and first goes up by the rows that the prompt took at the old width. If the prompt has wrapped since, the
# shell stops too low, and the rows above stay on the screen:
#
#     60 columns                      40 columns, wrapped           after the shell drew its prompt again
#     ┌──────────────────────────┐    ┌────────────────┐            ┌────────────────┐
#     │~ ················ 12:34  │    │~ ··············│            │~ ··············│ ◀── left behind
#     │> ▌                       │    │·· 12:34        │ ◀─┐        │~ ······· 12:34 │
#     └──────────────────────────┘    │> ▌             │ ──┘ up 1   │> ▌             │
#                                     └────────────────┘            └────────────────┘
#
# The emulator can empty the rows of the prompt before it wraps the lines, as the shell draws them again anyway. For
# that it needs to know which rows are the prompt, and that the shell draws all of them. Escape sequences say so,
# which terminals and shells call *semantic prompt marks*:
#
#     ESC ] 133 ; P                 the prompt starts here
#     ESC ] 133 ; A                 the same, on a new line
#     ESC ] 133 ; A ; redraw=1      the same, and the shell draws the whole prompt after a change of size, from now on
#     ESC ] 133 ; C                 the prompt and the typed line end here, and the output of the command starts
#
# Some shells and themes mark the start of their prompt themselves, such as fish 4 and powerlevel10k, but do not say that
# they draw it again. So the server makes each zsh and fish print the third mark once when it starts, and the
# others at each prompt and command. It leaves bash as it is: bash finds the start of its prompt after a change of
# width by itself, and draws only the last row of the prompt again.
#
# TODO: a zsh or fish that the user starts inside another shell, or over ssh, gets no marks from here.

# zsh reads `.zshenv` first, from the folder ZDOTDIR or else the home folder. The server gives it a folder with this
# file, which puts the ZDOTDIR of the user back, reads the user's own `.zshenv`, and adds the marks. The marks go to
# the terminal itself, because a theme can redirect the output of zsh while it starts.
const ZSHENV = raw"""
if (( ${+DATABROWSER_ZDOTDIR} )); then
    export ZDOTDIR=$DATABROWSER_ZDOTDIR
    unset DATABROWSER_ZDOTDIR
else
    unset ZDOTDIR
fi
if [[ -o interactive ]]; then
    _databrowser_prompt() { print -n '\e]133;P\a' >$TTY }
    _databrowser_command() { print -n '\e]133;C\a' >$TTY }
    typeset -ga precmd_functions preexec_functions
    precmd_functions+=(_databrowser_prompt)
    preexec_functions+=(_databrowser_command)
    print -n '\e]133;A;redraw=1\a\e]133;C\a' >$TTY
fi
[[ ! -r ${ZDOTDIR-$HOME}/.zshenv ]] || source ${ZDOTDIR-$HOME}/.zshenv
"""

# The command that fish runs after the configuration of the user.
const FISH = raw"""
function _databrowser_prompt --on-event fish_prompt; printf '\e]133;P\a'; end
function _databrowser_command --on-event fish_preexec; printf '\e]133;C\a'; end
printf '\e]133;A;redraw=1\a\e]133;C\a'
"""

"""
    with_marks(command, args, env, folder) -> (args, env)

The arguments and the variables with which the shell `command` marks its prompts. They are `args` and `env` for any
other command, and for a shell that runs with arguments, such as a script. The file for zsh goes into `folder`.
"""
function with_marks(command::String, args::Vector{String}, env::Dict{String,String}, folder::String)
    isempty(args) || return args, env
    shell = basename(command)
    shell == "fish" && return ["--init-command", FISH], env
    shell == "zsh" || return args, env
    files = mkpath(joinpath(folder, "zsh"))
    ## Another desktop app can start a zsh at the same time, so a complete file is always there.
    file = joinpath(files, ".zshenv")
    new = file * "." * string(getpid())
    write(new, ZSHENV)
    Base.rename(new, file)
    marked = merge(env, Dict("ZDOTDIR" => files))
    own = get(env, "ZDOTDIR", get(ENV, "ZDOTDIR", ""))
    isempty(own) || (marked["DATABROWSER_ZDOTDIR"] = own)
    return args, marked
end
