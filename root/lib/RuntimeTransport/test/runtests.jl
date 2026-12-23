# ReTestItems runs the test items of every file named `*_tests.jl` in this folder. To run the items of
# one file, call `ReTestItems.runtests("lib/RuntimeTransport/test/transport_tests.jl")`.
using ReTestItems, RuntimeTransport

runtests(RuntimeTransport)
