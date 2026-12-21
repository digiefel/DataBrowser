"""
The bytes of memory that the process `pid` uses, also those that the system compressed or moved to
the disk. The resident memory that `ps` shows leaves these out, so it stops growing when the computer
runs out of memory. On macOS this is the memory that Activity Monitor shows. It includes the memory
that Julia freed and macOS has not taken back yet. `nothing` when the process has ended.
"""
function used_memory(pid::Integer=getpid())::Union{Nothing,Int}
    if Sys.isapple()
        ## `ri_phys_footprint` of `rusage_info_v4`, its eighth number after 16 bytes of identifier.
        info = zeros(UInt64, 64)
        ccall(:proc_pid_rusage, Cint, (Cint, Cint, Ptr{UInt64}), pid, 4, info) == 0 || return nothing
        return Int(info[10])
    end
    path = "/proc/$pid/status"
    isfile(path) || return nothing
    kib = [parse(Int, split(line)[2]) for line in eachline(path) if startswith(line, r"VmRSS|VmSwap")]
    return isempty(kib) ? nothing : 1024 * sum(kib)
end
