# What the panel asks of the window of a figure, beyond what every backend of Makie does. The screen of
# WgpuMakie has them in its field `services`. `plain_window` stands in for the screens of
# other backends.
#
# - `lock`: held by each task that changes a figure
# - `start`: starts a task on the thread that handles the events of the window
# - `update_once(change!)`: runs `change!`, and shows all of its changes in one frame
# - `updated`: an Observable that tells when the window has shown a change
# - `fingers()`: how two fingers moved in the present scroll event, as `(; phase, points)`, or `nothing`
# - `moves_scenes`: whether the window moves a scene by the `scroll_offset` of its camera
# - `open(title)`: a new window
# TODO: without `updated`, the panel misses a zoom of the user until the next edit.
plain_window() = (;
    lock = PLAIN_LOCK, start = schedule, update_once = change! -> change!(), updated = Makie.Observable(nothing),
    fingers = () -> nothing, moves_scenes = false, open = title -> Makie.current_backend().Screen(),
)
const PLAIN_LOCK = ReentrantLock()

services(figure::Makie.Figure) = services(figure.scene)
function services(scene::Scene)
    for screen in Makie.root(scene).current_screens
        hasproperty(screen, :services) && return screen.services
    end
    return plain_window()
end
