# A source for the tests of how the workspace takes changes of files: the files of a folder, as a
# `DirectorySource` lists them, reported when the test calls `scan!`. The folder's own source
# hears of a change from the operating system some time later; with `scan!`, the test knows that the
# workspace has the change when the call returns. The tests of `DirectorySource` itself use real
# changes. A test setup includes this file.

using DataBrowserSources: DataBrowserSources, DirectorySource, SourceDirectory
using CancellationTokens: register

struct ScannedFolder <: DataBrowserAPI.AbstractDataSource
    folder::DirectorySource
    ## While a workspace has the source open: the requests of `scan!`, each with the event that it
    ## waits for.
    scans::Ref{Channel{Base.Event}}
end
ScannedFolder(root::AbstractString; name=nothing) = ScannedFolder(DirectorySource(root; name), Ref(Channel{Base.Event}(0)))

DataBrowserAPI.id(source::ScannedFolder) = DataBrowserAPI.id(source.folder)
DataBrowserAPI.label(source::ScannedFolder) = DataBrowserAPI.label(source.folder)
DataBrowserAPI.open_source(source::ScannedFolder) = (DataBrowserAPI.open_source(source.folder); source)
DataBrowserAPI.members(source::ScannedFolder, directory::SourceDirectory) = DataBrowserAPI.members(source.folder, directory)
Base.read(source::ScannedFolder, ids::Vector{String}) = read(source.folder, ids)

function DataBrowserAPI.watch_source(source::ScannedFolder, on_change; cancel_token)
    scans = source.scans[] = Channel{Base.Event}(Inf)
    registration = register(() -> close(scans), cancel_token)
    folder = source.folder
    function report()
        found = DataBrowserAPI.AbstractDataSourceItem[]
        DataBrowserSources.walk!(found, folder, folder.root_path, cancel_token)
        on_change(DataBrowserAPI.SourceChanges(found; complete=true))
    end
    try
        report()
        for scanned in scans
            report()
            notify(scanned)
        end
    finally
        close(registration)
    end
    return nothing
end

"""
    scan!(source::ScannedFolder)

Report the files of the folder of `source` as they are now, and return when the workspace has
applied them.
"""
function scan!(source::ScannedFolder)
    scanned = Base.Event()
    put!(source.scans[], scanned)
    wait(scanned)
    return nothing
end
