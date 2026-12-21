# The output of one terminal, kept on disk. Every byte has a *position*: the count of bytes that the
# terminal produced before it. The bytes are in a folder of block files of `BLOCK` bytes each, and
# the name of a block file is the position of its first byte:
#
# ```text
#     <id>.output/00000000000000000000    positions 0 to 4194303
#     <id>.output/00000000000004194304    positions 4194304 to ...
# ```
#
# Dropping the oldest output deletes the oldest block file.

"""The size of one block file, and the most bytes that one read returns."""
const BLOCK = 4 << 20

"""
    Output

The output of one terminal. `start` is the first position still kept, always the first position of
a block; `stop` is the position after the last byte; `limit` is the most bytes to keep, and 0
keeps everything.
"""
mutable struct Output
    folder::String
    start::Int
    stop::Int
    limit::Int
    # The block file that holds the position `stop`, once it is open.
    last::Union{IOStream,Nothing}
    # True after `remove!`: a process that still prints has nowhere to write.
    removed::Bool
end

block_name(block::Integer) = lpad(string(block), 20, '0')

"""
    Output(folder::String, limit::Int) -> Output

Open the output kept in `folder`, which is empty for a new terminal.
"""
function Output(folder::String, limit::Int)
    mkpath(folder)
    blocks = sort!([parse(Int, name) for name in readdir(folder) if all(isdigit, name)])
    start = isempty(blocks) ? 0 : first(blocks)
    stop = isempty(blocks) ? 0 : last(blocks) + filesize(joinpath(folder, block_name(last(blocks))))
    return Output(folder, start, stop, limit, nothing, false)
end

"""
    append!(output::Output, bytes::AbstractVector{UInt8})

Add `bytes` after the last position, then drop the oldest blocks beyond the limit.
"""
function Base.append!(output::Output, bytes::AbstractVector{UInt8})
    done = 0
    while done < length(bytes) && !output.removed
        ## A block that is full is followed by a new file.
        block = output.stop ÷ BLOCK * BLOCK
        if output.last === nothing || output.stop == block
            output.last === nothing || close(output.last)
            output.last = open(joinpath(output.folder, block_name(block)); append=true)
        end
        count = min(block + BLOCK - output.stop, length(bytes) - done)
        write(output.last, view(bytes, done+1:done+count))
        flush(output.last)
        output.stop += count
        done += count
    end
    ## The block being written is always kept.
    while output.limit > 0 && output.stop - output.start > output.limit && output.start + BLOCK <= output.stop
        rm(joinpath(output.folder, block_name(output.start)); force=true)
        output.start += BLOCK
    end
    return output
end

"""
    read(output::Output, from::Int, to::Int) -> Vector{UInt8}

The kept part of the positions `from` up to, but without, `to`: at most `BLOCK` bytes of it.
"""
function Base.read(output::Output, from::Int, to::Int)::Vector{UInt8}
    first = max(from, output.start)
    stop = min(to, output.stop, first + BLOCK)
    bytes = Vector{UInt8}(undef, max(stop - first, 0))
    done = 0
    ## Each block file gives the part of the range that it holds.
    while done < length(bytes)
        position = first + done
        block = position ÷ BLOCK * BLOCK
        count = min(block + BLOCK - position, length(bytes) - done)
        file = open(joinpath(output.folder, block_name(block)))
        try
            seek(file, position - block)
            GC.@preserve bytes unsafe_read(file, pointer(bytes, done + 1), count)
        finally
            close(file)
        end
        done += count
    end
    return bytes
end

"""
    close(output::Output)

Close the file that `output` appends to. Windows deletes no file that is open, so close an output
before another one on the same folder drops its blocks. The next `append!` opens the file again.
"""
function Base.close(output::Output)
    output.last === nothing || close(output.last)
    output.last = nothing
    return nothing
end

"""
    remove!(output::Output)

Delete the output from disk.
"""
function remove!(output::Output)
    output.removed = true
    output.last === nothing || close(output.last)
    output.last = nothing
    rm(output.folder; recursive=true, force=true)
    return nothing
end

"""
    clear!(output::Output)

Delete the kept bytes. The next byte has the position 0 again.
"""
function clear!(output::Output)
    close(output)
    for name in readdir(output.folder)
        all(isdigit, name) && rm(joinpath(output.folder, name); force=true)
    end
    output.start = output.stop = 0
    return output
end
