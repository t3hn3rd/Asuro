# app.ping

`PING <IPv4 address or hostname>` sends ten ICMP echo requests through
`/dev/net/protocol/icmp/echo`. For a hostname, it creates the reversed label path
under `/dev/net/protocol/dns`, opens or creates its `@` file, and waits up to ten
seconds for the first IPv4 address. IPv4 literals go directly to ICMP.
It writes the IPv4 address, waits for the result on the same handle, and
prints the round-trip time or the reported error. It waits one second
between requests.
