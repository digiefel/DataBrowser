# ReTestItems runs the test items of every file named `*_tests.jl` in this folder. To run the items of
# one file, call `ReTestItems.runtests("lib/DataBrowserCore/test/tree_tests.jl")`.
using ReTestItems, DataBrowserCore

runtests(DataBrowserCore)
