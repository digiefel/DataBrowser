# Calls into the Objective-C runtime of macOS. An Objective-C object is a pointer, `id`; a method
# call sends a *selector*, the method's name, to an object through `objc_msgSend`, which this file
# calls with the exact types of each method, as the arm64 calling convention requires.

const LIBOBJC = "/usr/lib/libobjc.A.dylib"

"""An Objective-C object or class: a pointer."""
const id = Ptr{Cvoid}

const nil = C_NULL

"""
    objc_class(name::String) -> id

The Objective-C class named `name`, or `nil` when no loaded library defines it.
"""
objc_class(name::String) = ccall((:objc_getClass, LIBOBJC), id, (Cstring,), name)

"""
    selector(name::String) -> Ptr{Cvoid}

The selector of a method, such as `"setTitle:"`.
"""
selector(name::String) = ccall((:sel_registerName, LIBOBJC), Ptr{Cvoid}, (Cstring,), name)

"""
    @msg ReturnType receiver "selector:with:" argument::Type ...

Call the method `selector:with:` of `receiver`, with each argument written with its C type:

```julia
@msg Cvoid window "setTitle:" nsstring("A title")::id
```
"""
macro msg(ret, receiver, name, args...)
    types = Any[]
    values = Any[]
    for arg in args
        Meta.isexpr(arg, :(::)) || error("@msg: write each argument as value::Type")
        push!(values, arg.args[1])
        push!(types, arg.args[2])
    end
    return esc(:(ccall((:objc_msgSend, $LIBOBJC), $ret, (Ptr{Cvoid}, Ptr{Cvoid}, $(types...)),
                       $receiver, $selector($name), $(values...))))
end

"""
    nsstring(text::String) -> id

An `NSString` with the characters of `text`, released with the current autorelease pool.
"""
nsstring(text::String) = @msg id objc_class("NSString") "stringWithUTF8String:" text::Cstring

"""
    julia_string(object::id) -> String

The text of an `NSString`, or the description of any other object.
"""
function julia_string(object::id)::String
    object == nil && return ""
    description = @msg id object "description"
    return unsafe_string(@msg Cstring description "UTF8String")
end

"""
    new_object(class::id) -> id

A new object of `class`, made with `alloc` and `init`.
"""
new_object(class::id) = @msg id (@msg id class "alloc") "init"

"""
    define_class(name, superclass, protocol, methods) -> id

Define an Objective-C class that conforms to `protocol`, with `methods`, each one a selector, a C
function pointer made with `@cfunction`, and the types of the method in Objective-C's encoding (for
example `"v@:@"`: returns nothing, takes the object, the selector and one object). A class that
already exists is returned as it is.
"""
function define_class(name::String, superclass::String, protocol::String,
                      methods::Vector{Tuple{String, Ptr{Cvoid}, String}})::id
    existing = ccall((:objc_lookUpClass, LIBOBJC), id, (Cstring,), name)
    existing == nil || return existing
    class = ccall((:objc_allocateClassPair, LIBOBJC), id, (id, Cstring, Csize_t), objc_class(superclass), name, 0)
    conformed = ccall((:objc_getProtocol, LIBOBJC), id, (Cstring,), protocol)
    conformed == nil || ccall((:class_addProtocol, LIBOBJC), Bool, (id, id), class, conformed)
    for (name, implementation, types) in methods
        ccall((:class_addMethod, LIBOBJC), Bool, (id, Ptr{Cvoid}, Ptr{Cvoid}, Cstring),
              class, selector(name), implementation, types)
    end
    ccall((:objc_registerClassPair, LIBOBJC), Cvoid, (id,), class)
    return class
end

# An Objective-C *block*, a function that a method takes as an argument and calls later, as Apple's compiler lays it
# out in memory: https://clang.llvm.org/docs/Block-ABI-Apple.html
struct BlockDescriptor
    reserved::Culong
    size::Culong
end
struct Block
    class::Ptr{Cvoid}
    flags::Cint
    reserved::Cint
    invoke::Ptr{Cvoid}
    descriptor::Ptr{BlockDescriptor}
end
const BLOCK_DESCRIPTOR = Ref(BlockDescriptor(0, sizeof(Block)))

"""
    block(invoke::Ptr{Cvoid}) -> Ref{Block}

A block that calls `invoke`, a C function pointer made with `@cfunction`, with the pointer of the block as its first
argument. The caller keeps the result until the call. The flag says that the block holds no variables, so that the
system never copies it.
"""
block(invoke::Ptr{Cvoid}) = Ref(Block(cglobal((:_NSConcreteGlobalBlock, "/usr/lib/libSystem.B.dylib")), Cint(1 << 28), 0, invoke,
                                      Base.unsafe_convert(Ptr{BlockDescriptor}, BLOCK_DESCRIPTOR)))

"""
    load_framework(name::String)

Load a system framework, such as `"AppKit"`, so that its classes exist.
"""
function load_framework(name::String)
    path = "/System/Library/Frameworks/" * name * ".framework/" * name
    RTLD_NOW_GLOBAL = Cint(0x2 | 0x8)
    handle = ccall(:dlopen, Ptr{Cvoid}, (Cstring, Cint), path, RTLD_NOW_GLOBAL)
    handle == C_NULL && error("Failed to load the framework " * path)
    return nothing
end
