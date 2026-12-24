# The cross-section of a device and the potential in it. The project reads no data.
using DataBrowser

project = define_project("Wire"; sources=[])

# The view of the cross-section of a device, with its potential.
include("device.jl")
