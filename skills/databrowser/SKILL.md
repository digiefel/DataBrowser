---
name: databrowser
description: Runs Julia code in the running DataBrowser process, where the user's workspace, data, views and variables live, and where the user sees the code and its result. Use in a terminal of DataBrowser (the variable DATABROWSER_URL is set) to inspect or plot data, try code, or change the project or its views, instead of starting another Julia process.
---

# DataBrowser

Read the guide of the running version first. It says how to run code, and which REPLs run now:

```sh
curl -s "$DATABROWSER_URL"
```

If `DATABROWSER_URL` is empty, this terminal does not belong to DataBrowser. Tell the user to start you in a terminal
of DataBrowser, and don't start a Julia process of your own in its place.
