# Proposal: connection timeouts for Binaric

Status: proposal, not implemented upstream. Written against Binaric `68d930b`.

## Problem

`conn_read` blocks until bytes arrive or the peer closes. Nothing bounds that
wait. The same is true of `conn_write`, `tls_accept` (the TLS handshake), and
`tls_read`. A client that connects and sends nothing holds its task until it
closes, and a server that reads slowly holds the same way. Today nothing in
Binaric can give up on a stalled operation.

bhttpd runs one task per connection (`spawn`), so one stalled client no longer
blocks the others. That was verified on both HTTP and HTTPS: a silent
connection stayed open while further requests completed in about 10 ms. But
each stalled client still takes one task slot for as long as it stays open.
Once the host's task limit is reached, `spawn` is refused and new clients are
turned away. An attacker can open that many silent connections and keep the
server unusable. Timeouts are the fix, and the runtime has no primitive for
them.

Keep-alive depends on the same primitive. Without an idle timeout, an
idle keep-alive client holds its task forever, so keep-alive stays off in
bhttpd until this lands.

## What exists and why it is not enough

- `chan_send_after` is a timer. It sends a message after a delay. It cannot
  cancel or interrupt a read that is already blocked.
- `sleep_ms` pauses the calling task. It does not affect a read on another task.
- Closing a connection from another task is not possible. A `(cap conn)` is
  linear and lives with exactly one task.

So a timeout has to be part of the read itself, or a socket option that the
read respects.

## Proposal

Add a socket-timeout contract, plus a matching errno on the read and write
results. The simplest version maps onto `SO_RCVTIMEO` and `SO_SNDTIMEO`.

### New contract

```
binaric.conn.set_timeouts/1
  in:      (cap conn) i64 i64          ; read_ms, write_ms; 0 means no timeout
  out:     (cap conn) bool i64         ; ok, errno
  effects: net
  cap law: preserve
```

- Sets the receive timeout (`SO_RCVTIMEO`) to `read_ms` and the send timeout
  (`SO_SNDTIMEO`) to `write_ms` on the underlying socket.
- Failure is returned as `(false, errno)`. The connection is not closed.
- Applies to every later `conn_read`, `conn_write`, and to `tls_accept`,
  `tls_read` and `tls_write` on that connection, because TLS runs over the same
  socket.

### errno on timeouts

When a read or write times out, the existing contracts already return
`(cap, false, errno)`. The proposal only asks that the errno be defined:

- `ETIMEDOUT` (110) for a timed-out read, write, or handshake.
- `EAGAIN` / `EWOULDBLOCK` (11) when the timeout elapses inside a TLS record
  (a `WouldBlock` from the TLS layer) should also map to `ETIMEDOUT`, so callers
  need only one check.

### Why socket options and not a per-call argument

A per-call timeout (`conn_read_t(conn, max, timeout_ms)`) would have to be added
to every read and handshake contract, and TLS would need its own copy. Setting
it once per connection, right after accept, covers the plain read, the TLS
handshake, and every later read or write, with one new contract.

### Limits to be clear about

- The timeout is per operation, not per request. A client that sends one byte
  every few seconds keeps a read alive. bhttpd reads each request in one
  `conn_read`, so that case is bounded by the timeout on that single read.
  A total deadline per connection is a separate, later primitive if needed.
- Applies only to connections on which `set_timeouts` was called. The default
  stays "no timeout", so existing programs are unchanged.

## What bhttpd does with it

Once the contract exists, the server work is small:

1. `worker_plain` and `worker_tls` call `conn_set_timeouts(conn, 10000, 10000)`
   before reading. The TLS handshake runs under the same timeout.
2. A stalled or timed-out client returns an error from `conn_read` or
   `tls_accept`. The worker closes the connection and its task ends, freeing the
   task slot.
3. Keep-alive can then be enabled: each worker loops, reading the next request
   with a short idle timeout (for example 5 s), capped at N requests per
   connection. `request_flags` already decides whether a request allows keep-alive.

## Test plan (upstream)

- A connection that sends nothing: `conn_read` with `read_ms = 100` returns
  `(false, ETIMEDOUT)` within about 100 ms, and the connection is still closable.
- A TLS connection that never sends a ClientHello: `tls_accept` times out with
  `ETIMEDOUT`.
- `set_timeouts(0, 0)` restores blocking behaviour.
- Existing tests pass unchanged.

## Alternatives considered

- **Event-driven read (poll or select) as a primitive.** More general, but a
  much larger change to the effect and scheduling model. Socket options are
  enough for the current need.
- **Hard limit on concurrent tasks plus refusing new connections.** Already
  available through the host's task limit. It bounds the damage but does not
  free slots from silent clients, so it stays a fallback, not a fix.
- **Doing nothing and documenting the risk.** Not acceptable for a server that
  will sit on a public landing site.

## Decision needed

Whether to propose `binaric.conn.set_timeouts/1` upstream as written, or prefer
a different shape (for example per-call timeouts). This document does not
change the Binaric repository.
