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
# `write_input`, `resize`, `exited`, `hang_up` and `close_terminal`.

"""
    Exit

How a process ended: with the exit code `code`, or by the signal `signal`, as text such as
`Terminated: 15`.
"""
struct Exit
    code::Union{Int,Nothing}
    signal::Union{String,Nothing}
end

@static if Sys.iswindows()
    include("pty_windows.jl")
else
    include("pty_unix.jl")
end
