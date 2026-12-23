# Processes on a *PTY*, the operating system's channel between a terminal process and the program
# that shows it: the process reads and writes its end as if it were a terminal, and the server reads
# and writes the other end, the *master*.
#
# ```text
#     server ── master ══ PTY ══ terminal ── the process (sh, julia, ...)
#                 │                 └─ standard input, output and error of the process
#                 └─ the bytes that the process prints, and the keys that it reads
# ```
#
# On macOS and Linux the PTY is a device of the kernel (`pty_unix.jl`). Windows has instead a
# *pseudo console*, ConPTY, which a helper process of Windows runs between two pipes
# (`pty_windows.jl`). Both give the server the same functions: `spawn`, `read_output!`,
# `write_input`, `resize`, `exited`, `hang_up` and `close_terminal`, and `attach` and `read_keys!` for the
# terminal where a program such as Julia started.

"""
    Exit

How a process ended: with the exit code `code`, or by the signal `signal`, as text such as
`Terminated: 15`.
"""
struct Exit
    code::Union{Int,Nothing}
    signal::Union{String,Nothing}
end

# After the first text, a terminal reports its focus with the keys of `FOCUSED` and `UNFOCUSED`.
const REPORT_FOCUS = "\e[?1004h"
const IGNORE_FOCUS = "\e[?1004l"
const FOCUSED = "\e[I"
const UNFOCUSED = "\e[O"

@static if Sys.iswindows()
    include("console_windows.jl")
    include("pty_windows.jl")
else
    include("pty_unix.jl")
    include("console_unix.jl")
end

# Write `bytes` to the outer terminal, unless it was detached.
function forward(attached::Attached, bytes::AbstractVector{UInt8})
    attached.detached && return nothing
    try
        write_outer(attached, Vector{UInt8}(bytes))
    catch
        ## The outer terminal closed.
    end
    return nothing
end

"""
    detach(attached::Attached)

Give the outer terminal back to the program that started in it, with the settings from before, and
stop passing keys and output.
"""
function detach(attached::Attached)
    attached.detached && return nothing
    forward(attached, codeunits(LAST_TEXT))
    attached.detached = true
    close_outer(attached)
    return nothing
end
