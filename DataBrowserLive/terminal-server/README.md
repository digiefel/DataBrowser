# Terminal server

The terminal server is a small background program that runs terminal processes, such as a shell,
and saves everything they print. The desktop client and the Julia process can restart while the
terminal processes keep running, because the terminal server is the process that holds them.

```
 clients (several at once)            terminal server                    terminal processes
+------------------------+  socket  +----------------------------+  PTY  +----------------+
| read output by position|<-------->| one PTY for each terminal  |<----->| sh, julia, ... |
| send input, resize     |          | output appended to disk    |       +----------------+
+------------------------+          +----------------------------+
                                       folder given with --folder
```

A *PTY* is the operating system's channel between a terminal process and the program that shows it.

## Run it

```bash
cargo build --release
target/release/terminal-server --folder <path> [--socket <path>] [--idle-seconds <number>]
```

- `--folder` is where the server keeps its files. A second server started on the same folder
  ends at once, so a client can start the server each time it needs it.
- `--socket` is the path of the socket. Without it, the socket is `terminal.sock` in the folder.
  The operating system limits a socket path to about 100 bytes, so give a shorter path when the
  folder is deep.
- `--idle-seconds` is how long the server keeps running with no running process and no client.
  The default is 60.

The server ends when it has been idle for that time, or when a client sends the request
`server.stop`.

## Files

```
<folder>/terminal.sock                     the socket
<folder>/terminals.json                    the list of terminals and their settings
<folder>/<id>.output/00000000000000000000  the output of the terminal <id>, in block files
<folder>/<id>.output/00000000000004194304
```

Every output byte has a *position*: the count of bytes that the terminal produced before it. A
position only goes up. The output of a terminal is a folder of block files of 4 MiB each, and the
name of a block file is the position of its first byte. The server appends each piece of output to
the last block file and keeps none of it in memory. A read of a range of positions reads only
that range from disk.

Each terminal has a `limit`, the most output bytes to keep. When the output is larger, the server
deletes the oldest block files. Positions keep counting, and each scan reports `start`, the first
position still kept. The default limit is 1 GiB, and a limit of 0 keeps everything.

## What survives

| Event | Processes | Output | Settings |
| --- | --- | --- | --- |
| A client restarts | keep running | kept | kept |
| The server or the machine restarts | **lost** | kept | kept |

No program can keep a process across a restart of the machine. When the server starts again,
each terminal that was running gets a new process with its saved command, arguments, folder,
environment and size. The output of the new process continues after the last position of the old
one. A terminal whose process had already exited stays exited.

## Protocol

The server speaks the runtime interface on a Unix domain socket. Each frame is a length of 4
bytes, little-endian, followed by one MessagePack map with a field `op`.

| Client sends | Server replies |
| --- | --- |
| `{"op":"hello"}` | `{"op":"hello","capabilities":["subscribe","scan","write","request"]}` |
| `{"op":"subscribe","address":A}` | `{"op":"revision","address":A,"revision":N}` at once, and again after each change |
| `{"op":"unsubscribe","address":A}` | nothing |
| `{"op":"scan","request":R,"address":A,"bytes":[from,to]}` | `{"op":"scan","request":R,"address":A,"revision":N,"start":S,"bytes":<binary>}` |
| `{"op":"scan","request":R,"address":A}` on a size or a status | `{"op":"scan","request":R,"address":A,"revision":N,"value":V}` |
| `{"op":"write","address":A,"value":V}` | nothing |
| `{"op":"request","request":R,"name":NAME,"arguments":{...}}` | `{"op":"reply","request":R,"result":...}` |

A message that fails gets `{"op":"error","message":"..."}`, with the `request` of the message if
it has one, and with its `address` if it has one. While a client is slow to read, the revisions
of one address collapse into the newest.

A terminal with the id `x` has four addresses:

| Address | Scan | Write | Revision |
| --- | --- | --- | --- |
| `terminal/x/output` | the kept bytes of the positions `from` up to, but without, `to` | | the position after the last byte |
| `terminal/x/input` | | bytes, sent to the process as if typed | |
| `terminal/x/size` | `{"rows","columns"}` | `{"rows","columns"}` resizes the PTY | the count of resizes |
| `terminal/x/status` | `{"state":"running"}` or `{"state":"exited","code":N}` | | goes up at each start and each exit |

One scan of an output returns at most 4 MiB. The first byte returned has the position `from`, or
`start` when `from` is already dropped. A reader that wants more asks again from the position
after the last byte it got. The status changes to `exited` only after the whole output is saved.

The requests:

- `terminal.start` with the arguments `id`, `command`, `args`, `folder`, `env`, `rows`, `columns`
  and `limit`. Only `id` is required, and it has only letters, digits, `-` and `_`. `env` is added
  to the environment of the server. If the terminal `id` already runs, it stays as it is. If its
  process has exited, the terminal takes the new settings and starts a new process. The result
  describes the terminal as `terminal.list` does.
- `terminal.stop` with the argument `id` stops the process, forgets the terminal and deletes its
  output.
- `terminal.list` gives every terminal with its settings and its status.
- `server.stop` stops every process and ends the server. The terminals stay saved, so they start
  again with the next server.

## Test it

```bash
cargo test
# The test with 200 MB of output, which prints the memory of the server and the time of a read:
cargo test --release -- --ignored --nocapture
```
