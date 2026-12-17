# The native library `libwgpu_makie_fonts` and the address of each of its functions, found when the
# package loads.

import Libdl

# The address of each library function that `@wmf` calls, by name; `find_library!` fills them.
const FUNCTIONS = Dict{Symbol, Base.RefValue{Ptr{Cvoid}}}()

"""
    @wmf name(args::Types...)::Return

Call the function `name` of `libwgpu_makie_fonts`, with the syntax of `@ccall`.
"""
macro wmf(expr)
    expr.head === :(::) || error("@wmf needs a return type: @wmf f(x::T)::R")
    call, ret = expr.args
    name = call.args[1]::Symbol
    args = call.args[2:end]
    address = get!(() -> Ref(C_NULL), FUNCTIONS, name)
    values = [a.args[1] for a in args]
    types = [a.args[2] for a in args]
    return esc(:(ccall($address[], $ret, ($(types...),), $(values...))))
end

function library_path()
    path = get(ENV, "WGPU_MAKIE_FONTS_LIB", "")
    isempty(path) || return path
    name = "libwgpu_makie_fonts." * Libdl.dlext
    target = joinpath(@__DIR__, "..", "..", "crates", "target")
    for profile in ("release", "debug")
        candidate = joinpath(target, profile, name)
        isfile(candidate) && return candidate
    end
    error("Could not find $name under $target. Build it with " *
          "`cargo build --release -p wgpu-makie-fonts` in lib/WgpuMakie/crates.")
end

function find_library!()
    handle = Libdl.dlopen(library_path())
    for (name, address) in FUNCTIONS
        address[] = Libdl.dlsym(handle, name)
    end
    return nothing
end
