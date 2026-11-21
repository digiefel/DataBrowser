// A mock host: speaks the runtime interface's protocol with one table view of 100 000 rows
// and one view of a kind that the client has no renderer for.
// `node test/mock-host.mjs` starts it at the client's default address.

import { WebSocketServer } from 'ws'
import { tableFromArrays, tableToIPC } from 'apache-arrow'
import { once } from 'node:events'
import { pathToFileURL } from 'node:url'

export const ROWS = 'view/t1/input/rows'
export const SELECTION = 'view/t1/output/selection'
export const SCROLL_TOP = 'view/t1/state/scrollTop'
const TOTAL = 100_000

const views = [
  { id: 't1', kind: 'table', inputs: { rows: ROWS }, outputs: { selection: SELECTION }, state: { scrollTop: SCROLL_TOP } },
  { id: 'p1', kind: 'plot', inputs: {}, outputs: {}, state: {} },
]

/** Start a host on `port`. `received` lists every message from clients; `publish` makes a new revision of an address. */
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

  // The table at an address, with the number of rows of the whole table.
  const scan = (address, [first, last] = [0, Infinity]) => {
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
    if (typeof values.get(address) === 'number') return [tableFromArrays({ value: Float64Array.of(values.get(address)) }), 1]
    throw new Error(`no table at ${address}`)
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
      if (op === 'write') {
        values.set(address, message.value)
        publish(address)
      }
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
  return { port: server.address().port, received, publish, close }
}

if (import.meta.url === pathToFileURL(process.argv[1]).href) {
  const host = await startHost(8710)
  console.log(`mock host at ws://127.0.0.1:${host.port}/runtime`)
}
