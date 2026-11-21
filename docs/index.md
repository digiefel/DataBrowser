# DataBrowser

DataBrowser is a Julia environment for scientific data. It reads data from files, databases,
instruments and other sources, processes it with your Julia code, and keeps the results.

You describe your data once, in a Julia project: how to read it, which measurements it contains and
how to process each of them. DataBrowser reads all of the data, processes what you select,
keeps the results between sessions, and updates them when the data changes.

From a script or the REPL you open the project, select measurements, and plot them.

## This documentation

- [Architecture](ARCHITECTURE.md) describes how the packages work together.
- [Code map](codemap.md) shows the types of every package, made from the code.
- [API](api.md) describes the public functions and types.
- The remaining pages show the Julia files of the repository, one file per page: its comments as
  text, and its code.
