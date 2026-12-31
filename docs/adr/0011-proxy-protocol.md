# Tell an App Which Device Connected

This is a design. None of it is built.

## Context

A web app runs on port 9001 of a computer. Its owner lets a phone and a laptop
open it through pai-sho.

The phone never connects to the app itself. It connects to pai-sho on the
computer, and pai-sho connects to the app on 127.0.0.1:9001. The laptop's
connection is made the same way. The app sees both come from 127.0.0.1, and
nothing in them proves which device it is. If the app needs to know, it has to
add a sign-in of its own.

pai-sho does know. Each device has a key, and proves it holds that key when it
connects ([0001](0001-directed-grants.md)). pai-sho has no way to tell the app.

The [PROXY protocol](https://www.haproxy.org/download/3.2/doc/proxy-protocol.txt)
is a way to tell it. pai-sho would write a short header at the start of each
connection to the app, ahead of the device's bytes, with the device's address in
it. Version 2 of the protocol has room for other values, and leaves types 0xE0
to 0xEF for applications to use. nginx, HAProxy, Envoy and Caddy can read the
header. It goes in front of any TCP traffic, so it works for TLS and for
protocols other than HTTP.

## Decision

### Turning it on

```bash
pai-sho port 9001 --proxy-protocol
pai-sho expose 9001 --to phone
```

`port` is a new command. After the first line, every new connection to 9001
starts with a version 2 header. `pai-sho port 9001 --plain` turns it off, and
`pai-sho list` shows which ports have it on.

The command works while the daemon runs, before or after the port is exposed.
Connections that are already open do not change. The daemon saves the setting
with the grants, so it is still on after a restart.

A flag on `expose` would let the setting differ from one device to the next, and
the app needs it to be the same for all of them. An app that expects the
header refuses a connection without it, and an app that does not expect it
takes the header for part of the request. A daemon option would need a restart to
change, and a restart drops every open connection.

### The header

For a device at 10.99.1.7:

| field | value | bytes |
|---|---|---|
| fixed start | v2 TCP4 | 16 |
| source | 10.99.1.7, port 0 | 6 |
| destination | 127.0.0.1:9001 | 6 |
| type 0xE0 | 6ec1492c...7ae70 | 67 |

Type 0xE0 is the device's key, as the 64 hex characters that `pai-sho list`
prints. It is the key the device proved it holds when it connected to the daemon.
The source port is 0 because the device has no TCP port for the connection.

The key could be sent as 32 raw bytes, but those can include a newline or a zero
byte. nginx passes the value on unchanged, and neither is allowed in an HTTP
header. Envoy replaces bytes that are not valid UTF-8 with `!` unless it is told
to use base64.

`handle_tunnel` in `src/tunnel.rs` would write the header as soon as it connects
to the app, before it copies anything from the device. If a device sends a
PROXY header of its own, the app receives it after pai-sho's, as ordinary
data.

### Devices without an address

nginx ignores the key in a header that has no address, so the device needs one.
Today a device gets an address when it first exposes a port to this machine
([0005](0005-auto-project-and-owned-resolver.md)). A phone that only connects to
ports here has none.

With this design, such a device gets an address the first time it connects to a
port with the header on. The address comes from the same range as the others, and
the daemon saves it, so the device keeps it.

### IPv6

Both addresses in the header have to be IPv4 or both IPv6, and pai-sho gives
devices IPv4 addresses. `port --proxy-protocol` is refused while the daemon runs
with an IPv6 `--host`. A daemon with an IPv6 `--host` does not start if a saved
port has the header on.

## Reading the key

These settings come from each project's documentation and source. They have not
been tried with a header from pai-sho.

nginx, from 1.23.2, can pass the key to an app as a request header:

```nginx
server {
    listen 127.0.0.1:9001 proxy_protocol;
    location / {
        proxy_set_header X-Pai-Sho-Key $proxy_protocol_tlv_0xE0;
        proxy_pass http://127.0.0.1:9002;
    }
}
```

HAProxy can do the same:

```haproxy
frontend app
    mode http
    bind 127.0.0.1:9001 accept-proxy
    http-request set-header X-Pai-Sho-Key %[fc_pp_tlv(0xE0)]
    default_backend app
```

If the device sent an `X-Pai-Sho-Key` header itself, both replace it.

In Envoy, a rule with `tlv_type: 0xE0` on the `proxy_protocol` listener filter
stores the key where access rules can match it. Caddy reads the address and has
no option for the other values.

## Tradeoffs

- Any program on this machine can connect to 127.0.0.1:9001 and send a header with
  any key in it. If the app has to keep local programs out, it needs another
  check.
- `curl 127.0.0.1:9001` stops working, unless it is run with
  `--haproxy-protocol` to send a header of its own.
- If a different app starts using 9001, it gets the header too, until someone
  runs `pai-sho port 9001 --plain`.
- If `expose` is run before `port`, a device that connects in between gets no
  header, and the app refuses the connection. Running `port` first avoids it.
- There are 253 addresses in the range. Once they are all taken, a device without
  one is refused on these ports, and the log says why.
