# ReTestItems runs the test items of every file named `*_tests.jl` in this folder. To run the items of
# one file, call `ReTestItems.runtests("lib/DataBrowserAnnotations/test/annotations_tests.jl")`.
using ReTestItems, DataBrowserAnnotations

runtests(DataBrowserAnnotations)
