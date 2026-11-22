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
cd ../src-tauri && cargo build -p terminal-server
target/debug/terminal-server --folder <path> [--idle-seconds <number>]
```

The server is a package of the Cargo workspace of the client, in `../src-tauri`, so both build
into the same folder. The client starts the server itself: it runs the file `terminal-server`
beside its own program, on the folder `databrowser.terminals` of the workspace.

- `--folder` is where the server keeps the output of its terminals. A second server started on
  the same folder ends at once, so a client can start the server each time it needs it.
- `--idle-seconds` is how long the server keeps running with no running process and no client.
  The default is 60.

The server ends when it has been idle for that time, or when a client sends the request
`server.stop`. A client that stays connected keeps the server running.

## Files

```
<folder>/terminal.socket                   a text file with the path of the socket
<folder>/<id>.output/00000000000000000000  the output of the terminal <id>, in block files
<folder>/<id>.output/00000000000004194304
```

The operating system limits the path of a socket to about 100 bytes, so the socket is the file
`terminal.sock` in a new temporary folder, and the server writes its path to the text file
`terminal.socket` in the folder. A client reads that file to find the server, as it reads
`databrowser.socket` to find the Julia host of a workspace.

Every output byte has a *position*: the count of bytes that the terminal produced before it. A
position only goes up. The output of a terminal is a folder of block files of 4 MiB each, and the
name of a block file is the position of its first byte. The server appends each piece of output to
the last block file and keeps none of it in memory. A read of a range of positions reads only
that range from disk.

Each terminal has a `limit`, the most output bytes to keep. When the output is larger, the server
deletes the oldest block files. Positions keep counting, and each scan reports `start`, the first
position still kept. The default limit is 1 GiB, and a limit of 0 keeps everything.

## What survives

The server keeps no list of its terminals. A client says what to start, with the request
`terminal.start`, each time it shows a terminal, and the request changes nothing for a terminal
that runs. DataBrowserLive takes the command, the arguments, the folder, the environment and the
limit from the state of the terminal view, which the workspace keeps in `databrowser.toml`.

| Event | Processes | Output |
| --- | --- | --- |
| A client restarts | keep running | kept |
| The server or the machine restarts | **lost** | kept |

No program can keep a process across a restart of the machine. A server that starts holds no
terminal: the status of every terminal is `absent` until a client starts it again. The new
process then writes its output after the last position of the old one, so the old output stays
readable at the same positions.

## Protocol

The server speaks the runtime interface on a Unix domain socket. Each frame is a length of 4
bytes, little-endian, followed by one MessagePack map with a field `op`.

| Client sends | Server replies |
| --- | --- |
| `{"op":"hello"}` | `{"op":"hello","capabilities":["subscribe","scan","write","request"]}` |
| `{"op":"subscribe","address":A}` | `{"op":"revision","address":A,"revision":N}` at once, and again after each change |
| `{"op":"unsubscribe","address":A}` | nothing |
| `{"op":"scan","request":R,"address":A,"range":[from,to]}` on an output | `{"op":"scan","request":R,"address":A,"kind":"bytes","revision":N,"bytes":<binary>,"range":[from,to],"total":N,"start":S}` |
| `{"op":"scan","request":R,"address":A}` on a size or a status | `{"op":"scan","request":R,"address":A,"kind":"structure","revision":N,"fields":[...],"total":N}` |
| `{"op":"write","address":A,"value":V}` | nothing |
| `{"op":"request","request":R,"address":A,"name":NAME,"arguments":{...}}` | `{"op":"reply","request":R,"result":...}` |

A message that fails gets `{"op":"error","message":"..."}`, with the `request` of the message if
it has one, and with its `address` if it has one. While a client is slow to read, the revisions
of one address collapse into the newest.

A scan reply has the form that the Julia host gives a value of the same kind (see
`docs/runtime-interface.md`): an output is `bytes`, and a size or a status is a `structure`,
whose `fields` hold the `name`, the `kind`, the `summary` and the `value` of each field.

A terminal with the id `x` has four addresses:

| Address | Scan | Write | Revision |
| --- | --- | --- | --- |
| `terminal/x/output` | the kept bytes of the positions `from` up to, but without, `to` | | the position after the last byte |
| `terminal/x/input` | | bytes, sent to the process as if typed | |
| `terminal/x/size` | the fields `rows` and `columns` | `{"rows","columns"}` resizes the PTY | the count of resizes |
| `terminal/x/status` | the field `state`, and `code` or `signal` after an exit | | goes up at each start and each exit |

One scan of an output returns at most 4 MiB. In the reply, `range` holds the positions of the
bytes returned, which start at `from`, or at `start`, the first position still kept, when `from`
is already dropped; `total` is the position after the last byte of the output. A reader that
wants more asks again from the end of `range`.

The `state` of a status is `running`, `exited`, or `absent` for a terminal that no client started
since the server started. A process that ended by itself has its exit code in `code`, and a
process ended by a signal has the name of the signal in `signal`, such as `Terminated: 15`. The
status changes to `exited` only after the whole output is saved. An address of an absent terminal
has the revision 0, and its subscribers get a new revision when the terminal starts.

A write to an input returns at once: the server keeps the bytes in a queue until the process
reads them, so a process that reads nothing delays no other message.

A request names its terminal by the address `terminal/<id>`. The id is any text without a `/`.

- `terminal.start` at `terminal/<id>`, with the arguments `command`, `args`, `folder`, `env`,
  `rows`, `columns` and `limit`, all optional. Without `command`, or with an empty one, the
  terminal runs the shell of the user; without `folder`, it starts in the folder of the server.
  `env` is added to the environment of the server. If the terminal already runs, it stays as it
  is. If its process has exited, the terminal takes the new settings and starts a new process.
  The result describes the terminal as `terminal.list` does.
- `terminal.stop` at `terminal/<id>` stops the process, forgets the terminal and deletes its
  output.
- `terminal.list` at `terminal/` gives every terminal that the server holds, with its settings
  and its status.
- `server.stop` at `terminal/` stops every process and ends the server, after its reply. The
  output of each terminal stays in the folder.

## Test it

```bash
cd ../src-tauri
cargo test -p terminal-server
# The test with 200 MB of output, which prints the memory of the server and the time of a read:
cargo test -p terminal-server --release -- --ignored --nocapture
```
