# The Service Behind a Port Learns Which Device Connected

This is a design. None of it is built.

## Context

A grant decides which device may reach a port ([0001](0001-directed-grants.md)).
Once the grant allows it, pai-sho opens a TCP connection to the service and
copies bytes in both directions. The service sees every connection come from
127.0.0.1, so it cannot tell the devices apart.

The [PROXY protocol](https://www.haproxy.org/download/3.2/doc/proxy-protocol.txt)
is a short header that a forwarder writes at the start of a TCP connection,
before any of the client's bytes. It carries the client's address. Version 2 can
also carry typed values, and types 0xE0 to 0xEF are reserved for an application's
own use. pai-sho can write the header without reading what it forwards, so it
works for TLS and for protocols other than HTTP.

## Decision

**A new command, `port`, says how the service on a port expects a connection to
start.**

```
pai-sho port 9001 --proxy-protocol
pai-sho expose 9001 --to rok
```

Every new tunnel to 9001 then starts with a version 2 header, whichever device it
came from. `pai-sho port 9001 --plain` turns it off. `list` shows which ports
have it.

The setting is not on `expose`, because it is a property of the service and
`expose` says who may reach it. A service that expects the header refuses a
connection without it, and one that does not expect it reads it as garbage.

It is not a daemon option either. Services come and go while the daemon runs, and
restarting the daemon drops every tunnel. So `port` works at any time, on a port
with grants or without. It applies to tunnels opened after it, and open ones carry
on as they were. The daemon saves it next to the grants, so it holds across a
restart.

**The header carries the device's key as text in type 0xE0.** The value is the
key as `pai-sho list` prints it: 64 hex characters. For a device at 10.99.1.7:

| field | value | bytes |
|---|---|---|
| fixed start | v2 TCP4 | 16 |
| source | 10.99.1.7, port 0 | 6 |
| destination | 127.0.0.1:9001 | 6 |
| type 0xE0 | 6ec1492c...7ae70 | 67 |

That is 95 bytes. The source port is 0 because a tunnel has no TCP port on the
device's side.

The raw key would be 32 bytes, but a config file could not use it safely. nginx
hands the value over as it arrived, and a raw key can contain a newline or a zero
byte, which cannot go in an HTTP header. Envoy replaces bytes that are not valid
UTF-8 with `!` unless told to use base64.

**A device gets an address the first time it opens a tunnel to one of these
ports.** Today a device gets one when it first exposes a port to us
([0005](0005-auto-project-and-owned-resolver.md)), so a phone that only connects
has none. The header needs one: nginx ignores the values in a header that has no
address. The address comes from the same range as any other surface and is saved
the same way, so the device keeps it.

**pai-sho writes the header in one write, before it copies anything from the
device.** `handle_tunnel` in `src/tunnel.rs` does this right after it connects.
The key is the one the device proved it holds when it connected to the daemon.
Anything the device sends comes after the header, so a device cannot supply its
own.

**`port --proxy-protocol` is refused while `--host` is IPv6.** The header holds two
addresses of the same family, and surfaces are IPv4. A daemon started with an IPv6
`--host` refuses to start while a saved port has the header on.

## Reading the key

nginx, from 1.23.2, passes it to an app as a request header:

```
server {
    listen 127.0.0.1:9001 proxy_protocol;
    location / {
        proxy_set_header X-Pai-Sho-Key $proxy_protocol_tlv_0xE0;
        proxy_pass http://127.0.0.1:9002;
    }
}
```

HAProxy:

```
frontend app
    mode http
    bind 127.0.0.1:9001 accept-proxy
    http-request set-header X-Pai-Sho-Key %[fc_pp_tlv(0xE0)]
    default_backend app
```

Both replace an `X-Pai-Sho-Key` that the device sent itself. Envoy's
`proxy_protocol` listener filter stores the value where its access rules can
match it, given a rule with `tlv_type: 0xE0`. Caddy reads the address and has no
option for the other values. These come from each project's documentation and
source, and have not been run against a pai-sho header.

## Tradeoffs

- **Any program on the machine can claim to be any device.** The service trusts
  a header from 127.0.0.1, and pai-sho is not the only program that can connect
  from there. A service that has to keep local programs out needs another check.
- **The port stops working for direct local use.** `curl 127.0.0.1:9001` fails,
  because it sends no header.
- **The setting stays with the port number.** If a different service takes over the
  port, it gets a header it does not expect until `port --plain`.
- **The order matters once.** A device that connects after `expose` and before
  `port` gets no header, and the service refuses it. Running `port` first avoids
  this.
- **More devices take up addresses.** The range holds 253. When it is full, a
  device with no address is refused on these ports, and the log says why.
