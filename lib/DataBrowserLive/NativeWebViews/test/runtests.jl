# Tests of the window program. The tests of files and options run everywhere; the tests that open a
# window run where a display exists, each in a process of its own, as the Julia host runs the program. The page of
# each test reports back with messages, which the program prints on standard output.
using NativeWebViews
using NativeWebViews: page_file, mime_type, parse_options, Options
using Test

@testset "files of the page" begin
    mktempdir() do parent
        folder = mkpath(joinpath(parent, "page"))
        write(joinpath(folder, "index.html"), "<p>page</p>")
        mkpath(joinpath(folder, "assets"))
        write(joinpath(folder, "assets", "main.js"), "")
        write(joinpath(parent, "secret.txt"), "secret")
        @test page_file(folder, "/") == joinpath(folder, "index.html")
        @test page_file(folder, "/assets/main.js") == joinpath(folder, "assets", "main.js")
        @test page_file(folder, "/missing.js") === nothing
        @test page_file(folder, "/assets") === nothing
        @test page_file(folder, "/../secret.txt") === nothing
        @test page_file(folder, "/assets/../../secret.txt") === nothing
        # A sibling folder whose name starts with the page folder's name stays out of reach.
        mkpath(joinpath(parent, "page2"))
        write(joinpath(parent, "page2", "x.js"), "")
        @test page_file(folder, "/../page2/x.js") === nothing
    end
    @test mime_type("a/module.wasm") == "application/wasm"
    @test startswith(mime_type("index.JS"), "text/javascript")
    @test mime_type("photo.jpg") == "image/jpeg"
    @test startswith(mime_type("index.html"), "text/html")
    @test mime_type("data.bin") == "application/octet-stream"
end

@testset "options" begin
    options = parse_options(["--folder", "dist", "--script", "window.a = 1"])
    @test options isa Options
    @test options.folder == abspath("dist")
    @test options.script == "window.a = 1"
    @test parse_options(["--url", "http://localhost:1420"]).url == "http://localhost:1420"
    @test parse_options(String[]) === nothing
    @test parse_options(["--url", "x", "--folder", "y"]) === nothing
    @test parse_options(["--folder"]) === nothing
    @test parse_options(["--colour", "red"]) === nothing
end

"""
    run_window(folder, script; timeout = 60) -> (lines, seconds)

Run the window program on the page in `folder` until the page sends "quit", and return the lines it
printed and the seconds from start to exit.
"""
function run_window(folder::String, script::String; timeout = 60)
    project = dirname(@__DIR__)
    command = `$(Base.julia_cmd()) --startup-file=no --threads=2 --project=$project -m NativeWebViews --folder $folder --script $script --title Test`
    output = Pipe()
    started = time()
    process = run(pipeline(command; stdout=output, stderr), wait=false)
    close(output.in)
    reader = @async readlines(output)
    if timedwait(() -> process_exited(process), timeout) == :timed_out
        kill(process)
        error("The window did not quit within $timeout seconds. It printed:\n" * join(fetch(reader), "\n"))
    end
    return fetch(reader), time() - started
end

const POST = "window.nativeWebViews.postMessage"

# On Linux the window needs a display; in a headless session, run the tests under `xvfb-run`.
if Sys.isapple() || Sys.iswindows() || (Sys.islinux() && (haskey(ENV, "DISPLAY") || haskey(ENV, "WAYLAND_DISPLAY")))
    @testset "window" begin
        mktempdir() do parent
            folder = mkpath(joinpath(parent, "page"))
            write(joinpath(parent, "secret.txt"), "secret")
            # The smallest WebAssembly module: the magic number and the version.
            write(joinpath(folder, "empty.wasm"), UInt8[0x00, 0x61, 0x73, 0x6d, 0x01, 0x00, 0x00, 0x00])
            write(joinpath(folder, "other.js"), "export const answer = 42;")
            write(joinpath(folder, "main.js"), """
                import { answer } from './other.js';
                const post = (text) => $POST(text);
                window.addEventListener('unhandledrejection', (event) => { post('error ' + event.reason); post('quit'); });
                post('first ' + window.databrowser);
                post('module ' + answer);
                await WebAssembly.instantiateStreaming(fetch('./empty.wasm'));
                post('wasm');
                post('missing ' + (await fetch('./missing.js')).status);
                post('escape ' + (await fetch('/%2e%2e/secret.txt')).status);
                post('gpu ' + ('gpu' in navigator));
                post('quit');
                """)
            write(joinpath(folder, "index.html"),
                  """<!DOCTYPE html><script type="module" src="./main.js"></script>""")
            lines, seconds = run_window(folder, "window.databrowser = 'ws://127.0.0.1:1421'")
            @info "The window ran its page and quit after $(round(seconds; digits=2)) s"
            @test lines[1] == "first ws://127.0.0.1:1421"
            @test "module 42" in lines
            @test "wasm" in lines
            @test "missing 404" in lines
            @test "escape 404" in lines
            @test !any(startswith("error"), lines)
            # WebKitGTK has no WebGPU in the builds of Linux distributions yet.
            Sys.islinux() || @test "gpu true" in lines
        end
    end

    @testset "several windows" begin
        mktempdir() do parent
            # Each window's page has a folder of its own, and says which one it is.
            for name in ("a", "b")
                folder = mkpath(joinpath(parent, name))
                write(joinpath(folder, "index.html"), """<!DOCTYPE html><script type="module">
                    $POST('$name ' + (await (await fetch('./name.txt')).text()));
                    </script>""")
                write(joinpath(folder, "name.txt"), "served from $name")
            end
            project = dirname(@__DIR__)
            command = `$(Base.julia_cmd()) --startup-file=no --threads=2 --project=$project $(joinpath(@__DIR__, "several_windows.jl")) $parent`
            output = Pipe()
            process = run(pipeline(command; stdout=output, stderr), wait=false)
            close(output.in)
            reader = @async readlines(output)
            if timedwait(() -> process_exited(process), 60) == :timed_out
                kill(process)
                error("The windows did not quit within 60 seconds. They printed:\n" * join(fetch(reader), "\n"))
            end
            lines = fetch(reader)
            @test success(process)
            @test "1 message a served from a" in lines
            @test "2 message b served from b" in lines
            @test "1 closed" in lines
        end
    end

    # The page also draws in a window that nobody sees.
    @testset "a picture of a part of the page in a $kind window" for kind in ("visible", "hidden")
        mktempdir() do parent
            folder = mkpath(joinpath(parent, "page"))
            # A red box of 40 by 20 pixels on blue. Two frames after the page has loaded, it is on the screen.
            write(joinpath(folder, "index.html"), """<!DOCTYPE html><body style="margin: 0; background: #0000ff">
                <div style="position: absolute; left: 100px; top: 50px; width: 40px; height: 20px; background: #ff0000"></div>
                <script>onload = () => requestAnimationFrame(() => requestAnimationFrame(() => $POST('drawn')))</script>""")
            file = joinpath(parent, "picture.png")
            project = dirname(@__DIR__)
            command = `$(Base.julia_cmd()) --startup-file=no --threads=2 --project=$project $(joinpath(@__DIR__, "picture.jl")) $folder $file $kind`
            @test occursin("no window: 0", read(command, String))
            picture = read(file)
            @test picture[1:8] == [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]
            # The picture has the pixels of the screen, which a sharp screen has more of than the page.
            size(k) = Int(ntoh(only(reinterpret(UInt32, picture[k:k+3]))))
            @test size(17) == 2size(21) && size(17) % 40 == 0
            haskey(ENV, "KEEP_PICTURE") && cp(file, ENV["KEEP_PICTURE"] * "-$kind.png"; force=true)
        end
    end
end
