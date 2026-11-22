// A mock host: speaks the runtime interface's protocol with a table view of 100 000 rows, a
// smaller table view, and one view of a kind that the client has no renderer for. It keeps the
// values written to `layout` and to the state of the views, as the workspace does.
// `node test/mock-host.mjs` starts it at the client's default address.

import { WebSocketServer } from 'ws'
import { Field, List, Utf8, tableFromArrays, tableToIPC, vectorFromArray } from 'apache-arrow'
import { once } from 'node:events'
import { pathToFileURL } from 'node:url'

export const ROWS = 'view/t1/input/rows'
export const SELECTION = 'view/t1/output/selection'
export const SCROLL_TOP = 'view/t1/state/scrollTop'
const TOTAL = 100_000

// The state of a table view, with the value that each one starts with.
const STATE = { scrollTop: 0, widths: {}, order: [], hidden: ['id'], sortBy: '', descending: false }
const table = id => ({
  id,
  kind: 'table',
  inputs: { rows: `view/${id}/input/rows` },
  outputs: { selection: `view/${id}/output/selection` },
  state: Object.fromEntries(Object.keys(STATE).map(name => [name, `view/${id}/state/${name}`])),
})
const views = [table('t1'), table('t2'), { id: 'm1', kind: 'map', inputs: {}, outputs: {}, state: {} }]

/**
 * Start a host on `port`. `received` lists every message from clients, `publish` makes a new
 * revision of an address, and `write` gives an address a value, as a write from a client does.
 */
export async function startHost(port = 0) {
  const server = new WebSocketServer({ port, path: '/runtime' })
  await once(server, 'listening')
  const received = []
  const revisions = new Map()
  const values = new Map()
  const subscriptions = new Map()
  const revision = address => revisions.get(address) ?? 1

  const publish = address => {
    revisions.set(address, revision(address) + 1)
    for (const [socket, addresses] of subscriptions) {
      if (addresses.has(address)) socket.send(JSON.stringify({ op: 'revision', address, revision: revision(address) }))
    }
  }

  const write = (address, value) => {
    values.set(address, value)
    publish(address)
  }

  // The table at an address, with the number of rows of the whole table. A scan of no rows still
  // gives the columns, which Arrow can only type from a cell: it is cut from a scan of one row.
  const scan = (address, [first, last] = [0, Infinity]) => {
    if (last <= first) return [scan(address, [0, 1])[0].slice(0, 0), scan(address, [0, 1])[1]]
    if (address === 'views') {
      const json = field => views.map(view => JSON.stringify(view[field]))
      const table = { id: views.map(view => view.id), kind: views.map(view => view.kind), inputs: json('inputs'), outputs: json('outputs'), state: json('state') }
      return [tableFromArrays(table), views.length]
    }
    if (address === ROWS) {
      const rows = []
      for (let row = Math.max(0, first); row < Math.min(TOTAL, last); row++) rows.push(row)
      const table = { id: rows.map(row => `item-${row}`), row: Int32Array.from(rows), name: rows.map(row => `item ${row}`), revision: Int32Array.from(rows, () => revision(ROWS)) }
      return [tableFromArrays(table), TOTAL]
    }
    if (address === 'view/t2/input/rows') {
      // The rows in the order of the state: by `sample`, the only column that this host sorts by.
      const down = values.get('view/t2/state/descending') ? -1 : 1
      const sorted = Array.from({ length: 400 }, (_, row) => row)
      if (values.get('view/t2/state/sortBy') === 'sample') sorted.sort((a, b) => down * ((a % 7) - (b % 7)) || a - b)
      const rows = sorted.slice(Math.max(0, first), Math.min(400, last))
      // A cell of each kind: a path, a list, a number, a missing value, and the JSON text of a
      // column whose cells have several types.
      const table = tableFromArrays({
        id: rows.map(row => `m-${row}`),
        sample: rows.map(row => `S${1 + (row % 7)}`),
        file: rows.map(row => `/data/cryostat/2026/cooldown-${row}/run/measurement-${row}.csv`),
        tags: vectorFromArray(rows.map(row => (row % 2 ? [] : ['good', 'checked'])), new List(new Field('item', new Utf8()))),
        temperature: Float64Array.from(rows, row => 4 + 2 * row),
        resistance: rows.map(row => (row % 3 === 1 ? null : 12 + 8 * Math.sin(row / 9))),
        mixed: rows.map(row => JSON.stringify(row % 2 ? 'text' : row / 8)),
      })
      table.schema.fields.at(-1).metadata.set('json', 'true')
      return [table, 400]
    }
    // The layout is one row with the value as JSON text; a workspace with no layout has no table there.
    if (address === 'layout' && values.has(address)) return [tableFromArrays({ value: [JSON.stringify(values.get(address))] }), 1]
    // A state or an output is one row with its value: a list of strings as a list, and a dictionary
    // as JSON text. An output that was never written holds a missing value.
    const [, role, name] = address.match(/^view\/\w+\/(state|output)\/(\w+)$/) ?? []
    if (!role) throw new Error(`no table at ${address}`)
    const value = values.get(address) ?? (role === 'state' ? STATE[name] : null)
    if (Array.isArray(value) || value === null) return [tableFromArrays({ value: vectorFromArray([value], new List(new Field('item', new Utf8()))) }), 1]
    return [tableFromArrays({ value: [typeof value === 'object' ? JSON.stringify(value) : value] }), 1]
  }

  server.on('connection', socket => {
    subscriptions.set(socket, new Set())
    socket.on('close', () => subscriptions.delete(socket))
    socket.on('message', data => {
      const message = JSON.parse(data)
      const { op, address, request } = message
      received.push(message)
      if (op === 'hello') socket.send(JSON.stringify({ op: 'hello', capabilities: ['subscribe', 'scan', 'write'] }))
      if (op === 'subscribe') {
        subscriptions.get(socket).add(address)
        socket.send(JSON.stringify({ op: 'revision', address, revision: revision(address) }))
      }
      if (op === 'unsubscribe') subscriptions.get(socket).delete(address)
      if (op === 'write') write(address, message.value)
      if (op === 'scan') {
        try {
          const [table, totalRows] = scan(address, message.rows)
          const columns = message.columns ? table.select(message.columns) : table
          socket.send(JSON.stringify({ op: 'scan', request, address, revision: revision(address), totalRows }))
          socket.send(tableToIPC(columns, 'stream'))
        } catch (error) {
          socket.send(JSON.stringify({ op: 'error', request, message: error.message }))
        }
      }
    })
  })

  const close = () => {
    for (const socket of server.clients) socket.terminate()
    return new Promise(resolve => server.close(resolve))
  }
  return { port: server.address().port, received, publish, write, close }
}

if (import.meta.url === pathToFileURL(process.argv[1]).href) {
  const host = await startHost(8710)
  console.log(`mock host at ws://127.0.0.1:${host.port}/runtime`)
}
