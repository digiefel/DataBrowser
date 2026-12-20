# ReTestItems runs the test items of every file named `*_tests.jl` in this folder. To run the items of
# one file, call `ReTestItems.runtests("lib/DataBrowserCache/test/keyed_values_tests.jl")`.
using ReTestItems, DataBrowserCache

runtests(DataBrowserCache)
